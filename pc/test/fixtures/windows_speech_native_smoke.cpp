// Synthetic Windows compatibility fixture only: no recording, playback, file
// output, private content, or product registration.
#include <sherpa-onnx/c-api/c-api.h>

#include <cmath>
#include <cstdio>
#include <filesystem>
#include <memory>
#include <string>

namespace {
bool ValidAudio(const SherpaOnnxGeneratedAudio *audio) {
  if (!audio || !audio->samples || audio->sample_rate != 22050 ||
      audio->n < 1000 || audio->n > 22050 * 15) {
    return false;
  }
  bool non_silent = false;
  for (int i = 0; i < audio->n; ++i) {
    const float sample = audio->samples[i];
    if (!std::isfinite(sample) || std::abs(sample) > 1.001f) return false;
    non_silent |= std::abs(sample) > 0.01f;
  }
  return non_silent;
}

int32_t StopOnFirstChunk(const float *samples, int32_t n, float, void *state) {
  auto &calls = *static_cast<int *>(state);
  if (samples && n > 0) ++calls;
  return 0;
}
}  // namespace

int wmain(int argc, wchar_t **argv) {
  if (argc != 2) return 2;
  const std::filesystem::path root(argv[1]);
  const auto weights = root / L"en_US-amy-medium.onnx";
  const auto tokens = root / L"tokens.txt";
  const auto data = root / L"espeak-ng-data";
  std::error_code error;
  if (!std::filesystem::is_regular_file(weights, error) ||
      !std::filesystem::is_regular_file(tokens, error) ||
      !std::filesystem::is_directory(data, error)) {
    return 3;
  }
  const auto weights_utf8 = weights.u8string();
  const auto tokens_utf8 = tokens.u8string();
  const auto data_utf8 = data.u8string();
  SherpaOnnxOfflineTtsConfig config{};
  config.model.num_threads = 2;
  config.model.provider = "cpu";
  config.model.vits.model = weights_utf8.c_str();
  config.model.vits.tokens = tokens_utf8.c_str();
  config.model.vits.data_dir = data_utf8.c_str();
  config.model.vits.noise_scale = 0.667f;
  config.model.vits.noise_scale_w = 0.8f;
  config.model.vits.length_scale = 1.0f;
  config.max_num_sentences = 1;
  using Audio = std::unique_ptr<const SherpaOnnxGeneratedAudio,
      decltype(&SherpaOnnxDestroyOfflineTtsGeneratedAudio)>;
  const std::unique_ptr<const SherpaOnnxOfflineTts,
      decltype(&SherpaOnnxDestroyOfflineTts)> tts(
      SherpaOnnxCreateOfflineTts(&config), SherpaOnnxDestroyOfflineTts);
  if (!tts) return 4;

  const char multiline[] = "The first synthetic line is short. "
      "The second line should not reach the callback. "
      "The third line is also synthetic.";
  SherpaOnnxGenerationConfig generation{};
  generation.speed = 1.0f;
  generation.silence_scale = 0.2f;
  int callbacks = 0;
  const Audio interrupted(SherpaOnnxOfflineTtsGenerateWithConfig(
      tts.get(), multiline, &generation, StopOnFirstChunk, &callbacks),
      SherpaOnnxDestroyOfflineTtsGeneratedAudio);
  if (callbacks != 1) return 5;
  const Audio complete(SherpaOnnxOfflineTtsGenerateWithConfig(
      tts.get(), multiline, &generation, nullptr, nullptr), SherpaOnnxDestroyOfflineTtsGeneratedAudio);
  if (!ValidAudio(complete.get()) ||
      (interrupted && interrupted->n >= complete->n)) return 6;
  const Audio fresh(SherpaOnnxOfflineTtsGenerateWithConfig(
      tts.get(), "Haley is ready offline.", &generation, nullptr, nullptr),
      SherpaOnnxDestroyOfflineTtsGeneratedAudio);
  if (!ValidAudio(fresh.get())) return 7;
  std::printf("PASS: native Amy synthesis; first callback stopped with %s; fresh audio %d Hz.\n",
      interrupted && interrupted->n > 0 ? "partial audio" : "no audio",
      fresh->sample_rate);
  return 0;
}
