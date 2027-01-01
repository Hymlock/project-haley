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
#include <fstream>
#include <sstream>
#include <thread>
#include <sys/mman.h>
#include <cerrno>
#include <fcntl.h>
#include <sys/stat.h>
#include <cstdlib>
#include <unistd.h>
#include "llama.h"
#include "mtmd.h"
#include "mtmd-helper.h"
#include "planner_json_boundary.h"
#include "repeat_guard.h"
#include "gemma4_image_prompt.h"
#include "vision_output.h"
#include "nlohmann/json.hpp"

static std::atomic<jlong> cancelled{0};
static std::atomic<long> cancelEpoch{0};  // a bump stops every job that began before it
static std::atomic<long> pagesInGen{0};  // a bump stops the read-in that runs (stop, a new owner, a release)
static std::mutex inference;
static std::once_flag ready;
using Clock = std::chrono::steady_clock;
struct Job {
    jlong id;
    Clock::time_point deadline;
    long epoch = cancelEpoch.load();
    bool was_cancelled() const { return cancelled.load() == id || cancelEpoch.load() != epoch; }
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
extern "C" JNIEXPORT void JNICALL Java_com_local_haley_agent_LocalChat_cancelAllNative(JNIEnv *, jclass) {
    cancelEpoch.fetch_add(1);
    pagesInGen.fetch_add(1);
}

extern "C" JNIEXPORT void JNICALL Java_com_local_haley_agent_LocalChat_stopPagesInNative(JNIEnv *, jclass) {
    pagesInGen.fetch_add(1);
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
struct OwnedBatch { llama_batch b; ~OwnedBatch() { llama_batch_free(b); } };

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
    // Two prompts stay read, each in its own sequence of the one context: the skill router's
    // question and the answer, asked one after the other for every request, would otherwise wipe
    // each other. A next prompt that starts with the same pieces as one of them reads only what
    // follows them (the same as reading them again).
    std::vector<llama_token> kept[2];
    int lastSlot = 0;
    void forget() { kept[0].clear(); kept[1].clear(); }
    void reset() {
        forget();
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
    // A finished chat answer keeps its prompt and what it wrote read, in its [slot], for the next prompt.
    std::vector<llama_token> keep;
    int slot = -1;  // -1: this call kept nothing apart, and the whole cache is wiped after it
    ~PlannerStepCleanup() {
        if (context) llama_set_abort_callback(context, nullptr, nullptr);
        if (!cache) return;
        if (context) {
            // Reuse allocations and weights. Only a finished answer's own sequence stays, cut back
            // to exactly what was read; a stopped or failed one, or anything the cache cannot cut
            // back, is wiped (its sequence, or all of it) and keeps only the loaded model.
            auto *memory = llama_get_memory(context);
            const auto at = static_cast<llama_pos>(keep.size());
            if (slot < 0) {
                llama_memory_clear(memory, true);
                cache->forget();
            } else if (succeeded && at > 0 && llama_memory_seq_rm(memory, slot, at, -1)
                    && llama_memory_seq_pos_min(memory, slot) == 0 && llama_memory_seq_pos_max(memory, slot) == at - 1) {
                cache->kept[slot] = std::move(keep);
            } else if (llama_memory_seq_rm(memory, slot, 0, -1)) {
                cache->kept[slot].clear();
            } else {
                llama_memory_clear(memory, true);
                cache->forget();
            }
        } else {
            cache->reset();
        }
    }
};

static jbyteArray generateChat(JNIEnv *e, jbyteArray path, jbyteArray prompt,
    jint tokens, jint threads, jlong id, jlongArray stats, jbyteArray compact = nullptr,
    jlong lease = 0, int window = 1024, int temperature = 0) {
    ChatTiming timing{e, stats};
    pagesInGen.fetch_add(1);  // whoever needs the model next goes first: a read-back holding it stops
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
        // The whole window for sliding-window layers too, so a kept prompt can be cut back; two
        // sequences in one shared cache of the same size (no more memory than one).
        cp.swa_full = lease > 0;
        cp.n_seq_max = lease > 0 ? 2 : 1;
        cp.kv_unified = true;
        if (ctx && (llama_n_ctx(ctx.get()) != cp.n_ctx || llama_n_seq_max(ctx.get()) != cp.n_seq_max)) { ctx.reset(); plannerCache.forget(); }
        if (!ctx) { ctx.reset(llama_init_from_model(model.get(), cp)); plannerCache.forget(); }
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
        // The start this prompt shares with the one still cached is not read again; at least the
        // last piece is always read, so the answer starts from fresh logits.
        int same = 0, slot = 0;
        auto *memory = llama_get_memory(ctx.get());
        if (lease && llama_n_seq_max(ctx.get()) >= 2) {
            // The sequence that shares the longest start with this prompt; with none, the one
            // used longer ago, so the other prompt stays read.
            int shared[2] = {0, 0};
            for (int k = 0; k < 2; ++k) {
                const auto &kept = plannerCache.kept[k];
                const int most = std::min(static_cast<int>(kept.size()), n - 1);
                while (shared[k] < most && kept[shared[k]] == ids[shared[k]]) ++shared[k];
            }
            slot = shared[0] == shared[1] ? 1 - plannerCache.lastSlot : (shared[1] > shared[0] ? 1 : 0);
            same = shared[slot];
            // Both share one cache: the other sequence is dropped when this one needs its room.
            const int other = 1 - slot;
            const int need = n + std::clamp(static_cast<int>(tokens), 1, 1024) + 64;
            if (static_cast<int>(plannerCache.kept[other].size()) + need > static_cast<int>(llama_n_ctx(ctx.get()))) {
                if (!llama_memory_seq_rm(memory, other, 0, -1)) { llama_memory_clear(memory, true); same = 0; plannerCache.forget(); }
                plannerCache.kept[other].clear();
            }
            if (same == 0 || !llama_memory_seq_rm(memory, slot, same, -1) || llama_memory_seq_pos_min(memory, slot) != 0
                    || llama_memory_seq_pos_max(memory, slot) != same - 1) {
                if (!llama_memory_seq_rm(memory, slot, 0, -1)) { llama_memory_clear(memory, true); plannerCache.forget(); }
                same = 0;
            }
            plannerCache.kept[slot].clear(); // nothing is kept while this answer changes its sequence
            plannerCache.lastSlot = slot;
            cleanup.slot = slot;
        } else if (lease) {
            llama_memory_clear(memory, true);
            plannerCache.forget();
        }
        OwnedBatch owned{llama_batch_init(256, 0, 1)};
        auto &batch = owned.b;
        // Pieces [at, at+count) of [ids] at their own positions in [slot]; logits for the last only.
        auto feed = [&](const llama_token *pieces, int at, int count) {
            batch.n_tokens = count;
            for (int k = 0; k < count; ++k) {
                batch.token[k] = pieces[k];
                batch.pos[k] = at + k;
                batch.n_seq_id[k] = 1;
                batch.seq_id[k][0] = slot;
                batch.logits[k] = k == count - 1;
            }
            return llama_decode(ctx.get(), batch);
        };
        for (int at = same; at < n; at += 256) {
            if (job.stop() || feed(ids.data() + at, at, std::min(256, n-at)))
                return reply(e, job.stop() ? "Stopped" : "Could not read prompt", false);
        }
        int written = n;
        if (lease && !compact) cleanup.keep.assign(ids.begin(), ids.begin() + n);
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
            if (feed(&token, written, 1)) {
                if (may_keep_partial()) break;
                return reply(e, job.stop() ? "Stopped" : "Could not complete inference", false);
            }
            ++written;
            // What it wrote is read in the cache too: a further stretch that goes on from it reads none of it again.
            if (!cleanup.keep.empty()) cleanup.keep.push_back(token);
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
    pagesInGen.fetch_add(1);  // whoever needs the model next goes first: a read-back holding it stops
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
        if (ctx && (llama_n_ctx(ctx.get()) != cp.n_ctx || llama_n_seq_max(ctx.get()) != 1)) ctx.reset();
        if (!ctx) ctx.reset(llama_init_from_model(model.get(), cp));
        else llama_set_n_threads(ctx.get(), threadCount, threadCount);
        plannerCache.forget(); // hearing reads from the start of sequence 0: no kept prompt stays
        if (ctx) llama_memory_clear(llama_get_memory(ctx.get()), true);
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

// The kept model's file as it is mapped in this process: read-only ranges of that file only (no
// engine buffer, cache or anything written is ever among them), page-aligned as the kernel gives them.
struct ModelRange { uintptr_t first; size_t second; off_t offset; };
static std::vector<ModelRange> modelRanges(const std::string &path) {
    std::vector<ModelRange> out;
    const auto slash = path.find_last_of('/');
    const std::string name = slash == std::string::npos ? path : path.substr(slash + 1);
    if (name.empty()) return out;
    struct stat st{};
    const unsigned long long want_inode = stat(path.c_str(), &st) == 0 ? static_cast<unsigned long long>(st.st_ino) : 0;
    if (want_inode == 0) return out;  // the file is gone: nothing of it is let go
    std::ifstream maps("/proc/self/maps");
    std::string line;
    while (std::getline(maps, line)) {
        std::istringstream in(line);
        std::string span, perms, offset, dev, inode, file;
        if (!(in >> span >> perms >> offset >> dev >> inode)) continue;
        std::getline(in, file);
        const auto start = file.find_first_not_of(' ');
        if (start == std::string::npos) continue;
        file = file.substr(start);
        // Only the read-only shared file mapping llama.cpp makes (PROT_READ, MAP_SHARED): never private memory.
        if (perms.size() < 4 || perms[0] != 'r' || perms[1] != '-' || perms[3] != 's') continue;
        if (want_inode != 0 && std::strtoull(inode.c_str(), nullptr, 10) != want_inode) continue;
        if (file.size() < name.size() + 1 || file.compare(file.size() - name.size(), name.size(), name) != 0
                || file[file.size() - name.size() - 1] != '/') continue;
        const auto dash = span.find('-');
        if (dash == std::string::npos) continue;
        const uintptr_t a = std::strtoull(span.substr(0, dash).c_str(), nullptr, 16), b = std::strtoull(span.substr(dash + 1).c_str(), nullptr, 16);
        if (b > a) out.push_back({a, b - a, static_cast<off_t>(std::strtoull(offset.c_str(), nullptr, 16))});
    }
    return out;
}

// Between answers the mapped model file is let go from this process (MADV_DONTNEED on its read-only
// file mapping): Android keeps the pages in its file cache while it has room, and the next answer
// maps them back from there. Only when the engine is idle; -1 when it is busy. Returns the bytes let go.
extern "C" JNIEXPORT jlong JNICALL Java_com_local_haley_agent_LocalChat_dropModelPagesNative(JNIEnv *, jclass) try {
    std::unique_lock<std::mutex> lock(inference, std::try_to_lock);
    if (!lock.owns_lock()) return -1;
    if (!plannerCache.model || plannerCache.path.empty()) return 0;
    jlong total = 0;
    for (const auto &r : modelRanges(plannerCache.path)) {
        if (madvise(reinterpret_cast<void *>(r.first), r.second, MADV_DONTNEED) == 0) total += static_cast<jlong>(r.second);
    }
    return total;
} catch (...) { return -1; }

// How much of the kept model file is in memory, in thousandths. With [waitMs] > 0 what is missing is
// read back once, in whole pieces, within that time, so the first answer after a load or a long rest
// does not crawl on pages from storage. -2: no model kept.
extern "C" JNIEXPORT jint JNICALL Java_com_local_haley_agent_LocalChat_modelPagesInNative(JNIEnv *, jclass, jint waitMs) try {
    std::string path;
    {
        std::unique_lock<std::mutex> lock(inference, std::try_to_lock);
        if (!lock.owns_lock()) return -1;  // an answer runs: it is bringing the pages in itself
        if (!plannerCache.model) return -2;
        path = plannerCache.path;
    }
    const long gen = pagesInGen.load();
    const auto stopped = [&] { return pagesInGen.load() != gen; };
    const auto ranges = modelRanges(path);
    if (ranges.empty()) return -2;
    const long page = sysconf(_SC_PAGESIZE);
    auto measure = [&](bool ask) {
        size_t in = 0, all = 0;
        std::vector<unsigned char> vec;
        for (const auto &r : ranges) {
            const size_t pages = (r.second + page - 1) / page;
            vec.assign(pages, 0);
            if (mincore(reinterpret_cast<void *>(r.first), r.second, vec.data()) != 0) continue;
            all += pages;
            size_t runStart = 0; bool inRun = false;
            for (size_t k = 0; k <= pages; ++k) {
                const bool missing = k < pages && !(vec[k] & 1);
                if (k < pages && !missing) ++in;
                if (!ask) continue;
                if (missing && !inRun) { runStart = k; inRun = true; }
                if (!missing && inRun) {
                    madvise(reinterpret_cast<void *>(r.first + runStart * page), (k - runStart) * page, MADV_WILLNEED);
                    inRun = false;
                }
            }
        }
        return all == 0 ? 0 : static_cast<int>(in * 1000 / all);
    };
    int now = measure(false);
    const auto until = Clock::now() + std::chrono::milliseconds(std::max(0, static_cast<int>(waitMs)));
    // What is missing is read in whole 8 MB pieces, never page by page: after a picture the phone
    // had dropped pages all over the file, and reading only the missing runs (thousands of small
    // reads) brought back almost nothing in 20 s (RedMagic, Dec 31 7:56 PM). The kernel is first
    // asked to read every such piece ahead, in large requests of its own, then each is read plainly.
    if (waitMs > 0 && now < 990 && !stopped()) {
        const int fd = open(path.c_str(), O_RDONLY | O_CLOEXEC);
        if (fd >= 0) {
            constexpr size_t PIECE = 8u << 20;
            const size_t perPiece = std::max<size_t>(1, PIECE / page);
            std::vector<unsigned char> vec;
            struct Want { off_t offset; size_t length; uintptr_t address; };
            std::vector<Want> wanted;
            for (const auto &r : ranges) {
                const size_t pages = (r.second + page - 1) / page;
                vec.assign(pages, 0);
                if (mincore(reinterpret_cast<void *>(r.first), r.second, vec.data()) != 0) continue;
                for (size_t k = 0; k < pages; k += perPiece) {
                    const size_t end = std::min(pages, k + perPiece);
                    bool missing = false;
                    for (size_t j = k; j < end && !missing; ++j) missing = !(vec[j] & 1);
                    if (!missing) continue;
                    const size_t len = std::min(end * page, r.second) - k * page;
                    wanted.push_back({r.offset + static_cast<off_t>(k * page), len, r.first + k * page});
                }
            }
            // Read-ahead is asked for a little ahead of the reads only (16 pieces, 128 MB), so the
            // stop and the time limit hold between calls and nothing read is pushed out by the
            // hints (review Dec 31).
            constexpr size_t AHEAD = 16;
            size_t hinted = 0;
            // Brought in through the mapping itself, one touch a page, so the pages are hers again:
            // pages only read into the cache stay unmapped, and the phone's own reclaim took them back
            // as fast as they came (RedMagic, Dec 31: 1 GB missing, 4 thousandths back in 20 s, while
            // the same storage reads 1.2 GB/s). The model is held while it is touched, so it cannot be
            // let go underneath; when it is busy, the plain read below is used instead.
            std::unique_lock<std::mutex> held(inference, std::try_to_lock);
            bool touch = held.owns_lock() && plannerCache.model && plannerCache.path == path;
            if (touch) {  // still the very mapping the pieces were measured in
                const auto again = modelRanges(path);
                touch = again.size() == ranges.size();
                for (size_t k = 0; touch && k < again.size(); ++k)
                    touch = again[k].first == ranges[k].first && again[k].second == ranges[k].second && again[k].offset == ranges[k].offset;
            }
            if (!touch && held.owns_lock()) held.unlock();
            std::vector<char> piece(touch ? 0 : PIECE);
            volatile unsigned char sink = 0;
            for (size_t i = 0; i < wanted.size(); ++i) {
                if (Clock::now() >= until || stopped()) break;
                for (; hinted < wanted.size() && hinted < i + AHEAD; ++hinted)
                    posix_fadvise(fd, wanted[hinted].offset, static_cast<off_t>(wanted[hinted].length), POSIX_FADV_WILLNEED);
                if (touch) {
                    const auto *at = reinterpret_cast<const volatile unsigned char *>(wanted[i].address);
                    for (size_t b = 0; b < wanted[i].length; b += page) {
                        sink = sink + at[b];
                        if ((b / page & 255) == 255 && stopped()) break;  // a stop or a new owner, within a piece too
                    }
                    continue;
                }
                ssize_t r;
                do { r = pread(fd, piece.data(), wanted[i].length, wanted[i].offset); } while (r < 0 && errno == EINTR);
                if (r < 0) break;
            }
            (void) sink;
            close(fd);
        }
        now = measure(false);
    }
    return now;  // read once; no waiting after it, the answer brings in whatever is still missing
} catch (...) { return -1; }

// Whether the chat model is still loaded under [lease]: a stopped or failed call keeps it.
extern "C" JNIEXPORT jboolean JNICALL Java_com_local_haley_agent_LocalChat_chatHeldNative(JNIEnv *, jclass, jlong lease) {
    pagesInGen.fetch_add(1);  // whoever needs the model next goes first: a read-back holding it stops
    std::lock_guard<std::mutex> lock(inference);
    return lease > 0 && plannerCache.lease == lease && plannerCache.model ? JNI_TRUE : JNI_FALSE;
}

extern "C" JNIEXPORT void JNICALL Java_com_local_haley_agent_LocalChat_releasePlannerNative(
    JNIEnv *, jclass, jlong lease) {
    pagesInGen.fetch_add(1);  // whoever needs the model next goes first: a read-back holding it stops
    std::lock_guard<std::mutex> lock(inference);
    if (lease > 0 && plannerCache.lease == lease) plannerCache.reset();
}

extern "C" JNIEXPORT jbyteArray JNICALL Java_com_local_haley_agent_LocalVision_describeNative(
    JNIEnv *e, jclass, jbyteArray model_path, jbyteArray projection_path,
    jbyteArray question, jbyteArray pixels, jint width, jint height, jlong id) {
    pagesInGen.fetch_add(1);  // whoever needs the model next goes first: a read-back holding it stops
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
            if (job.was_cancelled()) return reply(e, "Vision stopped", false);
            if (job.expired()) break; // the time is up: what was written is said, as cut short

            auto token = sample_no_loop(sampler.get(), ctx.get(), vocab, guard);
            if (llama_vocab_is_eog(vocab, token)) { finished = true; break; }
            if (i == budget) break;
            char piece[512];
            const int size = llama_token_to_piece(vocab, token, piece, sizeof(piece), 0, false);
            if (size < 0 || out.size() + size > haley::vision_bytes) break;
            if (size > 0) out.append(piece, size);
            if (llama_decode(ctx.get(), llama_batch_get_one(&token, 1))) {
                // The deadline stops decoding here too: what was written is kept, as cut short.
                if (job.expired() && !job.was_cancelled()) break;
                return reply(e, "Could not finish image inference", false);
            }
        }
        if (job.was_cancelled()) return reply(e, "Vision stopped", false);
        if (!finished) out = haley::partial_vision(out);
        return reply(e, out.empty() ? "No description produced" : out, !out.empty());
    } catch (...) { return reply(e, "Local vision inference did not complete", false); }
}

extern "C" JNIEXPORT jboolean JNICALL Java_com_local_haley_agent_LocalChat_validateQwenNative(
    JNIEnv *e, jclass, jbyteArray path, jlong id) {
    pagesInGen.fetch_add(1);  // whoever needs the model next goes first: a read-back holding it stops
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
