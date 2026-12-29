// Windows offline recognition adapter candidate, not registered in the app.
// Input: one 16 kHz signed 16-bit LE mono utterance, EOF-framed, no file paths
// in the body. Output: one UTF-8 transcript line; empty means no transcript.
// Caller must authenticate the staged runtime/model tree and enforce a worker
// deadline. This process cannot record, dispatch a command, or save audio.
#include "windows_local_model_file.h"

#include <fcntl.h>
#include <io.h>
#include <sherpa-onnx/c-api/c-api.h>

#include <algorithm>
#include <array>
#include <cstdio>
#include <filesystem>
#include <memory>
#include <string_view>
#include <vector>

namespace {
constexpr int kRate = 16000;
constexpr int kMaxFrames = 12 * kRate;
constexpr int kMinFrames = kRate / 10;
constexpr int kBlock = kRate / 10;
constexpr size_t kMaxTranscript = 4096;
}  // namespace

int wmain(int argc, wchar_t **argv) {
  if (argc != 2 ||
      GetFileType(GetStdHandle(STD_INPUT_HANDLE)) != FILE_TYPE_PIPE ||
      GetFileType(GetStdHandle(STD_OUTPUT_HANDLE)) != FILE_TYPE_PIPE ||
      _setmode(_fileno(stdin), _O_BINARY) == -1 ||
      _setmode(_fileno(stdout), _O_BINARY) == -1) return 2;

  std::vector<unsigned char> bytes(2 * kMaxFrames + 1);
  const size_t count = std::fread(bytes.data(), 1, bytes.size(), stdin);
  if (std::ferror(stdin) || !std::feof(stdin) ||
      count > 2 * kMaxFrames || count < 2 * kMinFrames || count % 2) return 2;
  const auto frames = static_cast<int>(count / 2);

  const std::filesystem::path root(argv[1]);
  const auto drive = GetDriveTypeW(root.root_path().c_str());
  if ((drive != DRIVE_FIXED && drive != DRIVE_REMOVABLE) ||
      !root.is_absolute()) return 3;
  const auto attrs = GetFileAttributesW(root.c_str());
  if (!(attrs & FILE_ATTRIBUTE_DIRECTORY) ||
      !haley::IsUsableLocalModelAttributes(attrs & ~FILE_ATTRIBUTE_DIRECTORY)) {
    return 3;
  }
  const auto encoder = root / L"encoder.onnx";
  const auto decoder = root / L"decoder.onnx";
  const auto joiner = root / L"joiner.onnx";
  const auto tokens = root / L"tokens.txt";
  for (const auto *path : {&encoder, &decoder, &joiner, &tokens}) {
    if (!haley::IsUsableLocalModelAttributes(GetFileAttributesW(path->c_str()))) {
      return 3;
    }
  }

  const auto enc = encoder.u8string(), dec = decoder.u8string();
  const auto join = joiner.u8string(), tok = tokens.u8string();
  SherpaOnnxOnlineRecognizerConfig cfg{};
  cfg.feat_config.sample_rate = kRate;
  cfg.feat_config.feature_dim = 80;
  cfg.model_config.transducer.encoder = enc.c_str();
  cfg.model_config.transducer.decoder = dec.c_str();
  cfg.model_config.transducer.joiner = join.c_str();
  cfg.model_config.tokens = tok.c_str();
  cfg.model_config.provider = "cpu";
  cfg.model_config.num_threads = 2;
  cfg.decoding_method = "greedy_search";
  const std::unique_ptr<const SherpaOnnxOnlineRecognizer, decltype(&SherpaOnnxDestroyOnlineRecognizer)>
      recognizer(SherpaOnnxCreateOnlineRecognizer(&cfg), SherpaOnnxDestroyOnlineRecognizer);
  if (!recognizer) return 3;
  const std::unique_ptr<const SherpaOnnxOnlineStream, decltype(&SherpaOnnxDestroyOnlineStream)>
      stream(SherpaOnnxCreateOnlineStream(recognizer.get()), SherpaOnnxDestroyOnlineStream);
  if (!stream) return 4;

  int rounds = 0;
  const auto advance = [&]() {
    while (SherpaOnnxIsOnlineStreamReady(recognizer.get(), stream.get())) {
      if (++rounds > 500) return false;
      SherpaOnnxDecodeOnlineStream(recognizer.get(), stream.get());
    }
    return true;
  };
  std::array<float, kBlock> pcm{};
  for (int from = 0; from < frames; from += kBlock) {
    const int n = (std::min)(kBlock, frames - from);
    for (int i = 0; i < n; ++i) {
      const int at = 2 * (from + i);
      const int bits = bytes[at] | (static_cast<int>(bytes[at + 1]) << 8);
      pcm[i] = (bits >= 32768 ? bits - 65536 : bits) / 32768.0f;
    }
    SherpaOnnxOnlineStreamAcceptWaveform(stream.get(), kRate, pcm.data(), n);
    if (!advance()) return 4;
  }
  SecureZeroMemory(bytes.data(), bytes.size());
  SecureZeroMemory(pcm.data(), sizeof(pcm));
  const std::array<float, kRate> tail{};
  SherpaOnnxOnlineStreamAcceptWaveform(stream.get(), kRate, tail.data(), kRate);
  SherpaOnnxOnlineStreamInputFinished(stream.get());
  if (!advance()) return 4;

  const std::unique_ptr<const SherpaOnnxOnlineRecognizerResult, decltype(&SherpaOnnxDestroyOnlineRecognizerResult)>
      result(SherpaOnnxGetOnlineStreamResult(recognizer.get(), stream.get()), SherpaOnnxDestroyOnlineRecognizerResult);
  if (!result || !result->text) return 4;
  const size_t size = strnlen_s(result->text, kMaxTranscript + 1);
  if (size > kMaxTranscript) return 4;
  const std::string_view text(result->text, size);
  if (text.find_first_of("\r\n") != std::string_view::npos ||
      (size && !MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS,
                 text.data(), static_cast<int>(size), nullptr, 0))) return 4;
  return std::fwrite(text.data(), 1, size, stdout) != size ||
                 std::fputc('\n', stdout) == EOF || std::fflush(stdout) == EOF ? 5 : 0;
}
