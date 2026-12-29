// Timing harness for FLUX.2 klein on the phone, with the same engine build as libhaley_image.so.
// usage: flux_bench <diffusion.gguf> <llm.gguf> <vae.safetensors> <side> <steps> <threads> <out.ppm> <prompt> [ref.ppm]
#include "stable-diffusion.h"
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <string>
#include <vector>

using Clock = std::chrono::steady_clock;
static long ms(Clock::time_point a) {
    return std::chrono::duration_cast<std::chrono::milliseconds>(Clock::now() - a).count();
}
static long rssMb() {
    FILE *f = fopen("/proc/self/status", "r");
    if (!f) return -1;
    char line[256]; long kb = -1;
    while (fgets(line, sizeof(line), f)) if (sscanf(line, "VmHWM: %ld", &kb) == 1) break;
    fclose(f);
    return kb / 1024;
}
#define OK(x) if ((x) != SD_STATUS_OK) { printf("failed: %s -> %s\n", #x, sd_get_last_error()); return 1; }

static Clock::time_point began = Clock::now();
static void say(enum sd_log_level_t level, const char *text, void *) {
    if (level >= SD_LOG_INFO && text) { printf("[%6ld] %s", ms(began), text); fflush(stdout); }
}

int main(int argc, char **argv) {
    if (argc < 9) return 2;
    if (getenv("SD_LOG")) sd_set_log_callback(say, nullptr);
    const int side = atoi(argv[4]), steps = atoi(argv[5]), threads = atoi(argv[6]);
    auto t = Clock::now();
    sd_opt_t *load = sd_ctx_opt_create(), *gen = sd_img_gen_opt_create();
    // "-" for the text model: a one-file model (the small SDXS), one step.
    const bool single = std::string(argv[2]) == "-";
    if (single) { OK(sd_opt_set_string(load, "model_path", argv[1])); }
    else {
        OK(sd_opt_set_string(load, "diffusion_model_path", argv[1]));
        OK(sd_opt_set_string(load, "llm_path", argv[2]));
        OK(sd_opt_set_string(load, "vae_path", argv[3]));
    }
    OK(sd_opt_set_int(load, "n_threads", threads));
    OK(sd_opt_set_bool(load, "enable_mmap", true));
    if (const char *b = getenv("SD_BACKEND")) OK(sd_opt_set_string(load, "backend", b));
    if (const char *b = getenv("SD_PARAMS_BACKEND")) OK(sd_opt_set_string(load, "params_backend", b));
    sd_ctx_t *ctx = nullptr;
    OK(sd_ctx_create(load, &ctx));
    printf("contextMs=%ld peakMb=%ld\n", ms(t), rssMb()); fflush(stdout);
    OK(sd_opt_set_string(gen, "prompt", argv[8]));
    OK(sd_opt_set_int(gen, "width", side));
    OK(sd_opt_set_int(gen, "height", side));
    OK(sd_opt_set_int(gen, "seed", 42));
    OK(sd_opt_set_int(gen, "sample.steps", steps));
    OK(sd_opt_set_float(gen, "sample.guidance.txt_cfg", 1.0));
    if (single) OK(sd_opt_set_string(gen, "sample.method", "euler_a"));
    if (argc > 9) {
        FILE *f = fopen(argv[9], "rb");
        int w = 0, h = 0, max = 0;
        if (!f || fscanf(f, "P6 %d %d %d", &w, &h, &max) != 3) { printf("ref unreadable\n"); return 1; }
        fgetc(f);
        std::vector<unsigned char> hwc(size_t(w) * h * 3), cwh(hwc.size());
        if (fread(hwc.data(), 1, hwc.size(), f) != hwc.size()) { printf("ref short\n"); return 1; }
        fclose(f);
        // Engine layout is [C,W,H] with the first dimension contiguous: same bytes as RGB rows.
        const int64_t shape[3] = {3, w, h};
        sd_tensor_t *ref = sd_tensor_create(SD_TENSOR_U8, 3, shape, hwc.data(), hwc.size());
        if (!ref) { printf("ref tensor: %s\n", sd_get_last_error()); return 1; }
        const sd_tensor_t *refs[] = {ref};
        OK(sd_opt_set_tensors(gen, "ref_images", refs, 1));
        sd_tensor_free(ref);
    }
    t = Clock::now();
    sd_result_t *result = nullptr;
    sd_status_t rc = sd_generate_image(ctx, gen, &result);
    printf("generateMs=%ld rc=%d peakMb=%ld err=%s\n", ms(t), (int) rc, rssMb(), rc == SD_STATUS_OK ? "" : sd_get_last_error());
    if (rc != SD_STATUS_OK || !result) return 1;
    const sd_tensor_t *px = sd_result_get_image(result, 0);
    if (!px) { printf("no image\n"); return 1; }
    printf("image type=%d rank=%zu dims=%lld,%lld,%lld bytes=%zu\n", (int) sd_tensor_type(px), sd_tensor_rank(px),
        (long long) sd_tensor_dim(px, 0), (long long) sd_tensor_dim(px, 1), (long long) sd_tensor_dim(px, 2), sd_tensor_byte_size(px));
    FILE *o = fopen(argv[7], "wb");
    if (o) {
        fprintf(o, "P6 %lld %lld 255\n", (long long) sd_tensor_dim(px, 1), (long long) sd_tensor_dim(px, 2));
        fwrite(sd_tensor_data(px), 1, sd_tensor_byte_size(px), o);
        fclose(o);
    }
    return 0;
}
