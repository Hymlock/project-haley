// Windows offline speech adapter candidate. Not registered in a release build.
#include "windows_local_model_file.h"
#include "windows_voice_playback_budget.h"

#include <audioclient.h>
#include <mmdeviceapi.h>
#include <fcntl.h>
#include <io.h>
#include <wrl/client.h>
#include <sherpa-onnx/c-api/c-api.h>

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <filesystem>
#include <memory>
#include <string_view>

using Microsoft::WRL::ComPtr;
namespace {
constexpr size_t kMaxInput = 4096;
constexpr int kRate = haley::kVoiceRate;

struct Apartment {
  HRESULT result = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
  ~Apartment() { if (SUCCEEDED(result)) CoUninitialize(); }
};

bool Play(const SherpaOnnxGeneratedAudio &audio) {
  if (!audio.samples || audio.sample_rate != kRate || audio.n <= 0 ||
      audio.n > haley::kVoiceMaxFrames) return false;
  for (int i = 0; i < audio.n; ++i) {
    if (!std::isfinite(audio.samples[i])) return false;
  }
  Apartment apartment;
  if (FAILED(apartment.result)) return false;
  ComPtr<IMMDeviceEnumerator> devices;
  ComPtr<IMMDevice> endpoint;
  ComPtr<IAudioClient> stream;
  ComPtr<IAudioRenderClient> render;
  if (FAILED(CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr,
          CLSCTX_INPROC_SERVER, IID_PPV_ARGS(devices.GetAddressOf()))) ||
      FAILED(devices->GetDefaultAudioEndpoint(eRender, eMultimedia,
          endpoint.GetAddressOf())) ||
      FAILED(endpoint->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr,
          reinterpret_cast<void **>(stream.GetAddressOf())))) return false;
  const WAVEFORMATEX format{WAVE_FORMAT_PCM, 1, kRate, kRate * 2, 2, 16, 0};
  if (FAILED(stream->Initialize(AUDCLNT_SHAREMODE_SHARED,
          AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM |
          AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY, 2000000, 0, &format, nullptr)) ||
      FAILED(stream->GetService(IID_PPV_ARGS(render.GetAddressOf())))) return false;
  UINT32 capacity = 0;
  if (FAILED(stream->GetBufferSize(&capacity)) || !capacity) return false;
  UINT32 sent = 0;
  const auto frames = static_cast<UINT32>(audio.n);
  const auto queue = [&](UINT32 available) {
    const UINT32 count = (std::min)(available, frames - sent);
    if (!count) return true;
    BYTE *bytes = nullptr;
    if (FAILED(render->GetBuffer(count, &bytes))) return false;
#ifdef HALEY_VOICE_QA_SILENT
    if (FAILED(render->ReleaseBuffer(count, AUDCLNT_BUFFERFLAGS_SILENT))) return false;
#else
    auto *pcm = reinterpret_cast<int16_t *>(bytes);
    for (UINT32 i = 0; i < count; ++i) {
      pcm[i] = static_cast<int16_t>(
          std::clamp(audio.samples[sent + i], -1.0f, 1.0f) * 32767.0f);
    }
    if (FAILED(render->ReleaseBuffer(count, 0))) return false;
#endif
    sent += count;
    return true;
  };
  if (!queue(capacity) || FAILED(stream->Start())) return false;
#ifdef HALEY_VOICE_QA_SILENT
  std::fputs("qa-rendering\n", stderr);
  std::fflush(stderr);
#endif
  const auto started_at = GetTickCount64();
  haley::PlaybackBudget budget(frames);
  bool drained = false;
  while (true) {
    UINT32 pending = 0;
    if (FAILED(stream->GetCurrentPadding(&pending)) || pending > capacity ||
        pending > sent) break;
    const auto state = budget.Observe(GetTickCount64() - started_at, sent - pending);
    if (state != haley::PlaybackState::running) {
      drained = state == haley::PlaybackState::finished;
      break;
    }
    if (!queue(capacity - pending)) break;
    Sleep(10);
  }
  const auto stopped = stream->Stop();
  return SUCCEEDED(stopped) && SUCCEEDED(stream->Reset()) && drained;
}
}  // namespace

int wmain(int argc, wchar_t **argv) {
  if (argc != 2 ||
      GetFileType(GetStdHandle(STD_INPUT_HANDLE)) != FILE_TYPE_PIPE ||
      GetFileType(GetStdHandle(STD_OUTPUT_HANDLE)) != FILE_TYPE_PIPE ||
      _setmode(_fileno(stdin), _O_BINARY) == -1) return 2;
  std::array<char, kMaxInput + 1> text{};
  const size_t n = std::fread(text.data(), 1, text.size(), stdin);
  if (std::ferror(stdin) || !std::feof(stdin) || !n || n > kMaxInput ||
      std::string_view(text.data(), n).find('\0') != std::string_view::npos ||
      !MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text.data(),
                           static_cast<int>(n), nullptr, 0)) return 2;

  const std::filesystem::path root(argv[1]);
  const auto drive = GetDriveTypeW(root.root_path().c_str());
  if ((drive != DRIVE_FIXED && drive != DRIVE_REMOVABLE) ||
      !root.is_absolute()) return 3;
  const auto weights = root / L"en_US-amy-medium.onnx";
  const auto tokens = root / L"tokens.txt";
  const auto dictionary = root / L"espeak-ng-data";
  const auto dict_attrs = GetFileAttributesW(dictionary.c_str());
  if (!haley::IsUsableLocalModelAttributes(GetFileAttributesW(weights.c_str())) ||
      !haley::IsUsableLocalModelAttributes(GetFileAttributesW(tokens.c_str())) ||
      dict_attrs == INVALID_FILE_ATTRIBUTES ||
      !(dict_attrs & FILE_ATTRIBUTE_DIRECTORY) ||
      !haley::IsUsableLocalModelAttributes(dict_attrs & ~FILE_ATTRIBUTE_DIRECTORY)) return 3;
  const auto weights_utf8 = weights.u8string();
  const auto tokens_utf8 = tokens.u8string();
  const auto dictionary_utf8 = dictionary.u8string();
  SherpaOnnxOfflineTtsConfig config{};
  config.model.provider = "cpu";
  config.model.num_threads = 2;
  config.model.vits.model = weights_utf8.c_str();
  config.model.vits.tokens = tokens_utf8.c_str();
  config.model.vits.data_dir = dictionary_utf8.c_str();
  config.model.vits.noise_scale = 0.667f;
  config.model.vits.noise_scale_w = 0.8f;
  config.model.vits.length_scale = 1.0f;
  config.max_num_sentences = 1;
  const std::unique_ptr<const SherpaOnnxOfflineTts, decltype(&SherpaOnnxDestroyOfflineTts)>
      engine(SherpaOnnxCreateOfflineTts(&config), SherpaOnnxDestroyOfflineTts);
  if (!engine) return 3;
  SherpaOnnxGenerationConfig generation{};
  generation.speed = 1.0f;
  generation.silence_scale = 0.2f;
  const std::unique_ptr<const SherpaOnnxGeneratedAudio,
      decltype(&SherpaOnnxDestroyOfflineTtsGeneratedAudio)> audio(
      SherpaOnnxOfflineTtsGenerateWithConfig(engine.get(), text.data(),
          &generation, nullptr, nullptr), SherpaOnnxDestroyOfflineTtsGeneratedAudio);
  if (!audio) return 4;
  if (audio->sample_rate == kRate && audio->n > haley::kVoiceMaxFrames) {
    return std::fputs("speech-too-long\n", stdout) < 0 ||
                   std::fflush(stdout) == EOF ? 5 : 0;
  }
  if (!Play(*audio)) return 4;
  return std::fputs("played\n", stdout) < 0 || std::fflush(stdout) == EOF ? 5 : 0;
}
