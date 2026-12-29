#include <jni.h>
#include <atomic>
#include <chrono>
#include <memory>
#include <string>
#include <vector>
#include <algorithm>
#include <mutex>
#include <cstdio>
#include <ctime>
#include <cmath>
#include "llama.h"
#include "mtmd.h"
#include "mtmd-helper.h"
#include "planner_json_boundary.h"
#include "repeat_guard.h"
#include "gemma4_image_prompt.h"
#include "vision_output.h"
#include "nlohmann/json.hpp"

static std::atomic<jlong> cancelled{0};
static std::mutex inference;
static std::once_flag ready;
using Clock = std::chrono::steady_clock;
struct Job {
    jlong id;
    Clock::time_point deadline;
    bool was_cancelled() const { return cancelled.load() == id; }
    bool expired() const { return Clock::now() >= deadline; }
    bool stop() const { return was_cancelled() || expired(); }
};
static constexpr bool can_keep_timed_reply(bool cancelled_by_owner, bool deadline_elapsed,
        bool structured, bool has_words, bool resident_chat) {
    return !cancelled_by_owner && deadline_elapsed && !structured && has_words && resident_chat;
}
static_assert(can_keep_timed_reply(false, true, false, true, true));
static_assert(!can_keep_timed_reply(true, true, false, true, true));
static_assert(!can_keep_timed_reply(false, true, true, true, true));
static_assert(!can_keep_timed_reply(false, false, false, true, true));
static_assert(!can_keep_timed_reply(false, true, false, false, true));
static bool abort_job(void *p) { return static_cast<Job *>(p)->stop(); }
static bool load_progress(float, void *p) { return !abort_job(p); }
static jbyteArray reply(JNIEnv *e, std::string value, bool success) {
    value.insert(value.begin(), success ? '+' : '-');
    jbyteArray result = e->NewByteArray(static_cast<jsize>(value.size()));
    if (result) e->SetByteArrayRegion(result, 0, static_cast<jsize>(value.size()),
        reinterpret_cast<const jbyte *>(value.data()));
    return result;
}
static std::string bytes(JNIEnv *e, jbyteArray input) {
    const auto n = e->GetArrayLength(input);
    std::string result(static_cast<size_t>(n), '\0');
    e->GetByteArrayRegion(input, 0, n, reinterpret_cast<jbyte *>(result.data()));
    return result;
}
// Diagnostics: engine messages (GPU/CPU placement, buffer sizes, warnings, errors) appended to a
// private file in Haley's own storage. llama.cpp never logs prompt or reply text.
static std::mutex diagMutex;
static std::string diagPath;
static void diag_log(ggml_log_level level, const char *text, void *) {
    if (!text) return;
    const std::string_view line(text);
    static const char *keep[] = {"offload", "GPU", "OpenCL", "opencl", "Adreno", "device", "buffer size",
                                 "KV", "n_ctx", "flash", "graph", "load time", "architecture", "type ="};
    bool wanted = level == GGML_LOG_LEVEL_WARN || level == GGML_LOG_LEVEL_ERROR;
    for (const char *k : keep) wanted = wanted || line.find(k) != std::string_view::npos;
    if (!wanted || line.find("input tensor") != std::string_view::npos) return;
    std::lock_guard<std::mutex> lock(diagMutex);
    if (diagPath.empty()) return;
    if (FILE *f = std::fopen(diagPath.c_str(), "a")) {
        std::fprintf(f, "%ld native %.*s", static_cast<long>(std::time(nullptr)), static_cast<int>(line.size()), line.data());
        if (line.empty() || line.back() != '\n') std::fputc('\n', f);
        std::fclose(f);
    }
}
// Greedy pick that refuses to continue a short repeating cycle (see repeat_guard.h).
static llama_token sample_no_loop(llama_sampler *greedy, llama_context *ctx,
                                  const llama_vocab *vocab, RepeatGuard &guard) {
    int32_t banned = -1;
    llama_token token;
    if (guard.banned(banned)) {
        const llama_logit_bias bias{banned, -INFINITY};
        llama_sampler *chain = llama_sampler_chain_init(llama_sampler_chain_default_params());
        llama_sampler_chain_add(chain, llama_sampler_init_logit_bias(llama_vocab_n_tokens(vocab), 1, &bias));
        llama_sampler_chain_add(chain, llama_sampler_init_greedy());
        token = llama_sampler_sample(chain, ctx, -1);
        llama_sampler_free(chain);
    } else {
        token = llama_sampler_sample(greedy, ctx, -1);
    }
    guard.accept(token);
    return token;
}

extern "C" JNIEXPORT void JNICALL Java_com_local_haley_agent_LocalChat_setDiagnosticsNative(JNIEnv *e, jclass, jbyteArray path) {
    {
        std::lock_guard<std::mutex> lock(diagMutex);
        diagPath = bytes(e, path);
    }
    llama_log_set(diag_log, nullptr);
}
// The phone kills a process that starts GPU work while it is not on screen (seen on the RedMagic:
// a plain kill during the OpenCL upload, five times out of five). Off-screen answers stay on the CPU.
static std::atomic<bool> cpuOnly{false};
extern "C" JNIEXPORT void JNICALL Java_com_local_haley_agent_LocalChat_setCpuOnlyNative(JNIEnv *, jclass, jboolean on) {
    cpuOnly.store(on == JNI_TRUE);
}
extern "C" JNIEXPORT void JNICALL Java_com_local_haley_agent_LocalChat_cancelNative(JNIEnv *, jclass, jlong id) {
    cancelled.store(id);
}
// Schema v1: microseconds, then counts only. No prompt or generated text.
struct ChatTiming {
    JNIEnv *env;
    jlongArray output;
    Clock::time_point began = Clock::now(), phase = began;
    jlong values[10] = {1, -1, -1, -1, -1, -1, -1, 0, 0, 0};
    static jlong micros(Clock::time_point a, Clock::time_point b) {
        return std::chrono::duration_cast<std::chrono::microseconds>(b-a).count();
    }
    void start() { if (output) phase = Clock::now(); }
    void mark(int index) { if (output) values[index] = micros(phase, Clock::now()); }
    ~ChatTiming() {
        if (!output || env->ExceptionCheck()) return;
        values[6] = micros(began, Clock::now());
        env->SetLongArrayRegion(output, 0, 10, values);
    }
};
using ChatModel = std::unique_ptr<llama_model, decltype(&llama_model_free)>;
using ChatContext = std::unique_ptr<llama_context, decltype(&llama_free)>;

using ChatEars = std::unique_ptr<mtmd_context, decltype(&mtmd_free)>;

struct PlannerCache {
    jlong lease = 0;
    std::string path;
    int threads = 0;
    bool cpu = false;
    ChatModel model{nullptr, llama_model_free};
    ChatContext context{nullptr, llama_free};
    // The model's own hearing (its audio encoder), kept with the model it belongs to.
    ChatEars ears{nullptr, mtmd_free};
    std::string earsPath;
    void reset() {
        ears.reset();
        earsPath.clear();
        context.reset();
        model.reset();
        lease = 0;
        path.clear();
        threads = 0;
    }
};
static PlannerCache plannerCache;  // Exclusively under inference mutex.

struct PlannerStepCleanup {
    PlannerCache *cache;
    llama_context *context = nullptr;
    bool succeeded = false;
    ~PlannerStepCleanup() {
        if (context) llama_set_abort_callback(context, nullptr, nullptr);
        if (!cache) return;
        if (context) {
            // Reuse allocations and weights, never a previous prompt or KV data. A stopped or
            // failed answer keeps the loaded model too: only its prompt state is wiped.
            llama_memory_clear(llama_get_memory(context), true);
        } else {
            cache->reset();
        }
    }
};

static jbyteArray generateChat(JNIEnv *e, jbyteArray path, jbyteArray prompt,
    jint tokens, jint threads, jlong id, jlongArray stats, jbyteArray compact = nullptr,
    jlong lease = 0, int window = 1024, int temperature = 0) {
    ChatTiming timing{e, stats};
    std::lock_guard<std::mutex> lock(inference);
    Job job{id, Clock::now() + std::chrono::minutes(5)};
    try {
        const auto modelPath = bytes(e, path);
        const int threadCount = std::clamp(static_cast<int>(threads), 1, compact ? 8 : 32);
        const bool onCpu = cpuOnly.load();
        // The loaded model stays for the next answer (loading it takes far longer than answering).
        // A new owner of the same model on the same engine takes it over; only another model, the
        // other engine or an unleased call lets it go.
        if (!lease || plannerCache.path != modelPath || plannerCache.cpu != onCpu) {
            plannerCache.reset();
        }
        if (lease) {
            plannerCache.cpu = onCpu;
            plannerCache.lease = lease;
            plannerCache.path = modelPath;
            plannerCache.threads = threadCount;
        }
        ChatModel localModel{nullptr, llama_model_free};
        ChatContext localContext{nullptr, llama_free};
        auto &model = lease ? plannerCache.model : localModel;
        auto &ctx = lease ? plannerCache.context : localContext;
        PlannerStepCleanup cleanup{lease ? &plannerCache : nullptr};
        if (job.stop()) return reply(e, "Stopped", false);
        timing.start();
        std::call_once(ready, [] { llama_backend_init(); });
        auto mp = llama_model_default_params();
        mp.n_gpu_layers = 99; // every layer on the GPU when one is available; otherwise the CPU
        static ggml_backend_dev_t noDevices[] = {nullptr};
        if (onCpu) {
            // Processor loads (Dec 26): map the file and skip the repacked second copy (CPU_REPACK,
            // about 2.8 GB on Gemma 4 E4B); the phone ended Haley at 4-6 GB with both in memory.
            mp.n_gpu_layers = 0; mp.devices = noDevices;
            mp.use_extra_bufts = false; mp.load_mode = LLAMA_LOAD_MODE_MMAP;
        }
        mp.progress_callback = load_progress;
        mp.progress_callback_user_data = &job;
        if (!model) model.reset(llama_model_load_from_file(modelPath.c_str(), mp));
        timing.mark(1);
        if (!model) return reply(e, job.stop() ? "Stopped" : "Could not open verified model", false);
        timing.start();
        const auto *vocab = llama_model_get_vocab(model.get());
        auto cp = llama_context_default_params();
        cp.n_ctx = window;
        cp.n_batch = 256;
        cp.n_ubatch = 128;
        cp.n_threads = cp.n_threads_batch = threadCount;
        // Attention cache on the GPU with flash attention: the RedMagic long planner prompt (786
        // tokens) gave clean JSON at about 186 tok/s reading and 12.5 tok/s writing (Dec 6 run).
        cp.offload_kqv = !onCpu;
        cp.op_offload = !onCpu;
        cp.flash_attn_type = LLAMA_FLASH_ATTN_TYPE_ENABLED;
        if (ctx && llama_n_ctx(ctx.get()) != cp.n_ctx) ctx.reset();
        if (!ctx) ctx.reset(llama_init_from_model(model.get(), cp));
        else llama_set_n_threads(ctx.get(), threadCount, threadCount);
        timing.values[9] = cp.n_threads;
        timing.mark(2);
        if (!ctx) return reply(e, "Not enough memory to start model", false);
        timing.start();
        cleanup.context = ctx.get();
        llama_set_abort_callback(ctx.get(), abort_job, &job);
        auto input = bytes(e, prompt);
        std::vector<llama_token> ids(window - 256);
        // Count with the actual resident model vocabulary before any prefill.
        // Only a complete alternative prompt may replace an oversized prompt;
        // never truncate tokenizer IDs through a goal or chat delimiter.
        auto encode = [&](const std::string &text) {
            return llama_tokenize(vocab, text.data(), static_cast<int>(text.size()),
                ids.data(), static_cast<int>(ids.size()), false, true);
        };
        int n = encode(input);
        if ((n <= 0 || n > 720) && compact) {
            const int compactCount = encode(bytes(e, compact));
            if (compactCount > 0) {
                n = compactCount;
            } else if (n > 0) {
                n = encode(input);  // Restore the complete original if it fit.
            } else {
                n = compactCount;
            }
        }
        timing.mark(3);
        timing.values[7] = n > 0 ? n : -static_cast<jlong>(n);
        if (n <= 0) return reply(e, "Prompt exceeds available model context", false);
        timing.start();
        for (int at = 0; at < n; at += 256) {
            if (job.stop() || llama_decode(ctx.get(), llama_batch_get_one(ids.data() + at, std::min(256, n-at))))
                return reply(e, job.stop() ? "Stopped" : "Could not read prompt", false);
        }
        timing.mark(4);
        timing.start();
        using Sampler = std::unique_ptr<llama_sampler, decltype(&llama_sampler_free)>;
        Sampler sampler(llama_sampler_init_greedy(), llama_sampler_free);
        if (temperature > 0 && !compact) {
            sampler.reset(llama_sampler_chain_init(llama_sampler_chain_default_params()));
            llama_sampler_chain_add(sampler.get(), llama_sampler_init_top_k(40));
            llama_sampler_chain_add(sampler.get(), llama_sampler_init_temp(temperature / 10.0f));
            llama_sampler_chain_add(sampler.get(), llama_sampler_init_dist(LLAMA_DEFAULT_SEED));
        }
        std::string out;
        PlannerJsonBoundary boundary;
        RepeatGuard guard;
        const int limit = std::min(std::clamp(static_cast<int>(tokens), 1, compact ? 192 : 1024),
                                   std::max(1, static_cast<int>(window) - n - 32));
        const auto may_keep_partial = [&] {
            return can_keep_timed_reply(job.was_cancelled(), job.expired(), compact != nullptr,
                !out.empty(), lease > 0);
        };
        for (int i=0; i<limit; ++i) {
            if (job.stop()) {
                if (may_keep_partial()) break;
                return reply(e, "Stopped", false);
            }
            auto token = sample_no_loop(sampler.get(), ctx.get(), vocab, guard);
            if (llama_vocab_is_eog(vocab, token)) break;
            ++timing.values[8];
            char piece[512];
            int len = llama_token_to_piece(vocab, token, piece, sizeof(piece), 0, false);
            if (len > 0 && static_cast<size_t>(len) <= sizeof(piece)) {
                const std::string_view chunk(piece, static_cast<size_t>(len));
                if (compact) {
                    const auto end = boundary.append(chunk);
                    if (end) {
                        const auto complete = out + std::string(chunk.substr(0, end));
                        const auto json = nlohmann::json::parse(complete, nullptr, false);
                        if (json.is_object() && json.contains("action") &&
                            json["action"].is_string() && !json["action"].get_ref<const std::string &>().empty() &&
                            json.contains("params") && json["params"].is_object()) {
                            out = complete;
                            break;
                        }
                    }
                }
                out.append(chunk.data(), chunk.size());
            }
            if (out.size() > (limit > 192 ? 32768 : 8192) || i+1 >= limit) break;
            if (llama_decode(ctx.get(), llama_batch_get_one(&token, 1))) {
                if (may_keep_partial()) break;
                return reply(e, job.stop() ? "Stopped" : "Could not complete inference", false);
            }
        }
        timing.mark(5);
        if (job.was_cancelled()) return reply(e, "Stopped", false);
        const bool partial = may_keep_partial();
        if (job.expired() && !partial) return reply(e, "Stopped", false);
        // Keep the words on a wall-clock deadline, but never reuse a partially decoded context.
        cleanup.succeeded = !partial && !out.empty();
        return reply(e, out.empty() ? "Model returned no answer" : out, !out.empty());
    } catch (...) { return reply(e, "Local inference did not complete", false); }
}

extern "C" JNIEXPORT jbyteArray JNICALL Java_com_local_haley_agent_LocalChat_generateNative(
    JNIEnv *e, jclass, jbyteArray path, jbyteArray prompt, jint tokens, jint threads, jlong id) {
    return generateChat(e, path, prompt, tokens, threads, id, nullptr);
}
extern "C" JNIEXPORT jbyteArray JNICALL Java_com_local_haley_agent_LocalChat_generateMeasuredNative(
    JNIEnv *e, jclass, jbyteArray path, jbyteArray prompt, jint tokens, jint threads, jlong id, jlongArray stats) {
    if (!stats || e->GetArrayLength(stats) != 10) return reply(e, "Invalid timing buffer", false);
    return generateChat(e, path, prompt, tokens, threads, id, stats);
}

extern "C" JNIEXPORT jbyteArray JNICALL Java_com_local_haley_agent_LocalChat_generateLeasedPlannerNative(
    JNIEnv *e, jclass, jbyteArray path, jbyteArray full, jbyteArray compact,
    jint tokens, jint threads, jlong id, jlongArray stats, jlong lease) {
    if (!compact || lease <= 0 || (stats && e->GetArrayLength(stats) != 10))
        return reply(e, "Invalid planner request", false);
    return generateChat(e, path, full, tokens, threads, id, stats, compact, lease);
}

// A plain chat answer that keeps the model loaded under `lease` for the next one.
extern "C" JNIEXPORT jbyteArray JNICALL Java_com_local_haley_agent_LocalChat_generateResidentNative(
    JNIEnv *e, jclass, jbyteArray path, jbyteArray prompt, jint tokens, jint threads, jlong id,
    jlongArray stats, jlong lease) {
    if (lease <= 0 || !stats || e->GetArrayLength(stats) != 10) return reply(e, "Invalid chat request", false);
    return generateChat(e, path, prompt, tokens, threads, id, stats, nullptr, lease);
}

extern "C" JNIEXPORT jboolean JNICALL Java_com_local_haley_agent_LocalChat_hasTuningNative(JNIEnv *, jclass) {
    return JNI_TRUE;
}

extern "C" JNIEXPORT jboolean JNICALL Java_com_local_haley_agent_LocalChat_hasLongAnswerNative(JNIEnv *, jclass) {
    return JNI_TRUE;
}

extern "C" JNIEXPORT jbyteArray JNICALL Java_com_local_haley_agent_LocalChat_generateTunedNative(
    JNIEnv *e, jclass, jbyteArray path, jbyteArray prompt, jint tokens, jint threads, jlong id,
    jlongArray stats, jlong lease, jint window, jint temperature) {
    if (lease <= 0 || !stats || e->GetArrayLength(stats) != 10 || window < 1024 || window > 8192 || window % 1024 != 0 ||
        temperature < 0 || temperature > 10) return reply(e, "Invalid chat settings", false);
    return generateChat(e, path, prompt, tokens, threads, id, stats, nullptr, lease, window, temperature);
}

// The chat model listens to speech itself: the sound goes through the model's audio encoder and
// the model writes what was said. The model, its context and the encoder all stay loaded between
// calls (same cache and lease as generateResidentNative), so a call costs encoding the sound,
// reading it and writing the words. stats: [1] model load, [2] context, [3] encoder load,
// [4] hearing and reading, [5] writing, [6] total (microseconds); [7] samples, [8] tokens written.
extern "C" JNIEXPORT jbyteArray JNICALL Java_com_local_haley_agent_LocalChat_hearResidentNative(
    JNIEnv *e, jclass, jbyteArray path, jbyteArray projector, jfloatArray pcm, jbyteArray prompt,
    jint tokens, jint threads, jlong id, jlongArray stats, jlong lease) {
    if (lease <= 0 || !stats || e->GetArrayLength(stats) != 10 || !pcm) return reply(e, "Invalid hearing request", false);
    ChatTiming timing{e, stats};
    std::lock_guard<std::mutex> lock(inference);
    Job job{id, Clock::now() + std::chrono::minutes(1)};
    try {
        const auto modelPath = bytes(e, path);
        const auto earsPath = bytes(e, projector);
        const int threadCount = std::clamp(static_cast<int>(threads), 1, 8);
        const bool onCpu = cpuOnly.load();
        if (plannerCache.path != modelPath || plannerCache.cpu != onCpu) plannerCache.reset();
        plannerCache.cpu = onCpu;
        plannerCache.lease = lease;
        plannerCache.path = modelPath;
        plannerCache.threads = threadCount;
        auto &model = plannerCache.model;
        auto &ctx = plannerCache.context;
        PlannerStepCleanup cleanup{&plannerCache};
        if (job.stop()) return reply(e, "Stopped", false);
        timing.start();
        std::call_once(ready, [] { llama_backend_init(); });
        auto mp = llama_model_default_params();
        mp.n_gpu_layers = 99;
        static ggml_backend_dev_t noDevices[] = {nullptr};
        if (onCpu) {
            // Processor loads (Dec 26): map the file and skip the repacked second copy (CPU_REPACK,
            // about 2.8 GB on Gemma 4 E4B); the phone ended Haley at 4-6 GB with both in memory.
            mp.n_gpu_layers = 0; mp.devices = noDevices;
            mp.use_extra_bufts = false; mp.load_mode = LLAMA_LOAD_MODE_MMAP;
        }
        mp.progress_callback = load_progress;
        mp.progress_callback_user_data = &job;
        if (!model) model.reset(llama_model_load_from_file(modelPath.c_str(), mp));
        timing.mark(1);
        if (!model) return reply(e, job.stop() ? "Stopped" : "Could not open verified model", false);
        timing.start();
        const auto *vocab = llama_model_get_vocab(model.get());
        auto cp = llama_context_default_params();
        cp.n_ctx = 1024;
        cp.n_batch = 256;
        cp.n_ubatch = 128;
        cp.n_threads = cp.n_threads_batch = threadCount;
        cp.offload_kqv = !onCpu;
        cp.op_offload = !onCpu;
        cp.flash_attn_type = LLAMA_FLASH_ATTN_TYPE_ENABLED;
        if (ctx && llama_n_ctx(ctx.get()) != cp.n_ctx) ctx.reset();
        if (!ctx) ctx.reset(llama_init_from_model(model.get(), cp));
        else llama_set_n_threads(ctx.get(), threadCount, threadCount);
        timing.values[9] = cp.n_threads;
        timing.mark(2);
        if (!ctx) return reply(e, "Not enough memory to start model", false);
        cleanup.context = ctx.get();
        llama_set_abort_callback(ctx.get(), abort_job, &job);
        timing.start();
        if (!plannerCache.ears || plannerCache.earsPath != earsPath) {
            plannerCache.ears.reset();
            auto vp = mtmd_context_params_default();
            vp.use_gpu = false;  // the encoder is small; the CPU avoids GPU kernels it was never run on
            vp.n_threads = std::min(threadCount, 4);
            vp.print_timings = false;
            plannerCache.ears.reset(mtmd_init_from_file(earsPath.c_str(), model.get(), vp));
            plannerCache.earsPath = earsPath;
        }
        timing.mark(3);
        auto *ears = plannerCache.ears.get();
        if (!ears || !mtmd_support_audio(ears)) {
            plannerCache.ears.reset();
            plannerCache.earsPath.clear();
            return reply(e, "This model cannot hear", false);
        }
        const jsize count = e->GetArrayLength(pcm);
        const int rate = mtmd_get_audio_sample_rate(ears);
        if (rate != 16000 || count < 1600 || count > 16000 * 30) return reply(e, "Unsupported sound", false);
        std::vector<float> sound(static_cast<size_t>(count));
        e->GetFloatArrayRegion(pcm, 0, count, sound.data());
        timing.values[7] = count;
        timing.start();
        using Bitmap = std::unique_ptr<mtmd_bitmap, decltype(&mtmd_bitmap_free)>;
        Bitmap heard(mtmd_bitmap_init_from_audio(sound.size(), sound.data()), mtmd_bitmap_free);
        if (!heard) return reply(e, "The sound could not enter the model", false);
        const auto text = bytes(e, prompt);
        if (text.size() > 2000 || text.find(mtmd_default_marker()) == std::string::npos)
            return reply(e, "Invalid hearing prompt", false);
        const mtmd_input_text input{text.c_str(), text.size(), false, true};
        using Chunks = std::unique_ptr<mtmd_input_chunks, decltype(&mtmd_input_chunks_free)>;
        Chunks chunks(mtmd_input_chunks_init(), mtmd_input_chunks_free);
        const mtmd_bitmap *bitmaps[]{heard.get()};
        if (!chunks || mtmd_tokenize(ears, chunks.get(), &input, bitmaps, 1))
            return reply(e, "The model could not take in this sound", false);
        llama_pos past = 0;
        if (job.stop() || mtmd_helper_eval_chunks(ears, ctx.get(), chunks.get(), 0, 0, cp.n_batch, true, &past))
            return reply(e, job.stop() ? "Stopped" : "Could not listen to the sound", false);
        timing.mark(4);
        timing.start();
        using Sampler = std::unique_ptr<llama_sampler, decltype(&llama_sampler_free)>;
        Sampler sampler(llama_sampler_init_greedy(), llama_sampler_free);
        std::string out;
        RepeatGuard guard;
        const int limit = std::clamp(static_cast<int>(tokens), 1, 96);
        for (int i = 0; i < limit; ++i) {
            if (job.stop()) return reply(e, "Stopped", false);
            auto token = sample_no_loop(sampler.get(), ctx.get(), vocab, guard);
            if (llama_vocab_is_eog(vocab, token)) break;
            ++timing.values[8];
            char piece[512];
            const int len = llama_token_to_piece(vocab, token, piece, sizeof(piece), 0, false);
            if (len > 0 && static_cast<size_t>(len) <= sizeof(piece)) out.append(piece, static_cast<size_t>(len));
            if (out.size() > 1024 || out.find('\n') != std::string::npos || i + 1 >= limit) break;
            if (llama_decode(ctx.get(), llama_batch_get_one(&token, 1)))
                return reply(e, job.stop() ? "Stopped" : "Could not complete hearing", false);
        }
        timing.mark(5);
        cleanup.succeeded = !out.empty();
        return reply(e, out.empty() ? "Nothing heard" : out, !out.empty());
    } catch (...) { return reply(e, "Local hearing did not complete", false); }
}

extern "C" JNIEXPORT void JNICALL Java_com_local_haley_agent_LocalChat_releasePlannerNative(
    JNIEnv *, jclass, jlong lease) {
    std::lock_guard<std::mutex> lock(inference);
    if (lease > 0 && plannerCache.lease == lease) plannerCache.reset();
}

extern "C" JNIEXPORT jbyteArray JNICALL Java_com_local_haley_agent_LocalVision_describeNative(
    JNIEnv *e, jclass, jbyteArray model_path, jbyteArray projection_path,
    jbyteArray question, jbyteArray pixels, jint width, jint height, jlong id) {
    std::lock_guard<std::mutex> lock(inference);
    Job job{id, Clock::now() + std::chrono::minutes(3)};
    try {
        if (job.stop()) return reply(e, "Vision stopped", false);
        if (width < 1 || height < 1 || width > 768 || height > 768 ||
            e->GetArrayLength(pixels) != width * height * 3)
            return reply(e, "Invalid local image", false);
        std::call_once(ready, [] { llama_backend_init(); });
        auto mp = llama_model_default_params();
        mp.n_gpu_layers = 0; mp.progress_callback = load_progress; mp.progress_callback_user_data = &job;
        using Model = std::unique_ptr<llama_model, decltype(&llama_model_free)>;
        Model model(llama_model_load_from_file(bytes(e, model_path).c_str(), mp), llama_model_free);
        if (!model) return reply(e, job.stop() ? "Vision stopped" : "Could not load the bundled vision model", false);
        auto cp = llama_context_default_params();
        cp.n_ctx = 2048; cp.n_batch = 256; cp.n_ubatch = 128;
        cp.n_threads = cp.n_threads_batch = 4; cp.offload_kqv = false;
        using Ctx = std::unique_ptr<llama_context, decltype(&llama_free)>;
        Ctx ctx(llama_init_from_model(model.get(), cp), llama_free);
        if (!ctx) return reply(e, "Not enough memory to open vision", false);
        llama_set_abort_callback(ctx.get(), abort_job, &job);
        auto vp = mtmd_context_params_default();
        vp.use_gpu = false; vp.n_threads = 4;
        using Vision = std::unique_ptr<mtmd_context, decltype(&mtmd_free)>;
        Vision vision(mtmd_init_from_file(bytes(e, projection_path).c_str(), model.get(), vp), mtmd_free);
        if (!vision || job.stop()) return reply(e, job.stop() ? "Vision stopped" : "Could not load the bundled image projector", false);
        auto rgb = bytes(e, pixels);
        using Bitmap = std::unique_ptr<mtmd_bitmap, decltype(&mtmd_bitmap_free)>;
        Bitmap bitmap(mtmd_bitmap_init(width, height, reinterpret_cast<const unsigned char *>(rgb.data())), mtmd_bitmap_free);
        if (!bitmap) return reply(e, "Image could not enter the model", false);
        const std::string prompt = haley::gemma4_image_prompt(mtmd_default_marker(), bytes(e, question));
        if (prompt.empty())
            return reply(e, "The image question contains an unsupported marker or is too long", false);
        const mtmd_input_text text{prompt.c_str(), prompt.size(), false, true};
        using Chunks = std::unique_ptr<mtmd_input_chunks, decltype(&mtmd_input_chunks_free)>;
        Chunks chunks(mtmd_input_chunks_init(), mtmd_input_chunks_free);
        const mtmd_bitmap * bitmaps[]{bitmap.get()};
        if (!chunks || mtmd_tokenize(vision.get(), chunks.get(), &text, bitmaps, 1))
            return reply(e, "The bundled model could not tokenize this image", false);
        llama_pos past = 0;
        if (job.stop() || mtmd_helper_eval_chunks(vision.get(), ctx.get(), chunks.get(), 0, 0, cp.n_batch, true, &past))
            return reply(e, job.stop() ? "Vision stopped" : "Could not evaluate the selected image", false);
        auto * vocab = llama_model_get_vocab(model.get());
        using Sampler = std::unique_ptr<llama_sampler, decltype(&llama_sampler_free)>;
        Sampler sampler(llama_sampler_init_greedy(), llama_sampler_free);
        std::string out;
        RepeatGuard guard;
        const int budget = haley::vision_budget(cp.n_ctx, past);
        bool finished = false;
        for (int i = 0; i <= budget; ++i) {
            if (job.stop()) return reply(e, "Vision stopped", false);
            auto token = sample_no_loop(sampler.get(), ctx.get(), vocab, guard);
            if (llama_vocab_is_eog(vocab, token)) { finished = true; break; }
            if (i == budget) break;
            char piece[512];
            const int size = llama_token_to_piece(vocab, token, piece, sizeof(piece), 0, false);
            if (size < 0 || out.size() + size > haley::vision_bytes) break;
            if (size > 0) out.append(piece, size);
            if (llama_decode(ctx.get(), llama_batch_get_one(&token, 1))) return reply(e, "Could not finish image inference", false);
        }
        if (job.stop()) return reply(e, "Vision stopped", false);
        if (!finished) out = haley::partial_vision(out);
        return reply(e, out.empty() ? "No description produced" : out, !out.empty());
    } catch (...) { return reply(e, "Local vision inference did not complete", false); }
}

extern "C" JNIEXPORT jboolean JNICALL Java_com_local_haley_agent_LocalChat_validateQwenNative(
    JNIEnv *e, jclass, jbyteArray path, jlong id) {
    std::lock_guard<std::mutex> lock(inference);
    Job job{id, Clock::now() + std::chrono::minutes(2)};
    try {
        if(job.stop())return JNI_FALSE;
        std::call_once(ready, [] { llama_backend_init(); });
        auto mp=llama_model_default_params();
        mp.n_gpu_layers=0;mp.vocab_only=true;
        mp.progress_callback=load_progress;mp.progress_callback_user_data=&job;
        using Model=std::unique_ptr<llama_model,decltype(&llama_model_free)>;
        Model model(llama_model_load_from_file(bytes(e,path).c_str(),mp),llama_model_free);
        if(!model||job.stop())return JNI_FALSE;
        char arch[64]={0};
        const int n=llama_model_meta_val_str(model.get(),"general.architecture",arch,sizeof(arch));
        if(n<=0||n>=static_cast<int>(sizeof(arch)))return JNI_FALSE;
        const std::string family(arch);
        if(family!="qwen2"&&family!="qwen3")return JNI_FALSE;
        const auto *tmpl=llama_model_chat_template(model.get(),nullptr);
        if(!tmpl||std::string(tmpl).find("<|im_start|>")==std::string::npos)return JNI_FALSE;
        return JNI_TRUE;
    } catch (...) {return JNI_FALSE;}
}
