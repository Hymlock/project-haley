// Silent Windows audio-session fixture. No speech or volume changes.
#include <windows.h>
#include <audioclient.h>
#include <mmdeviceapi.h>
#include <wrl/client.h>

#include <cstdio>
#include <memory>

using Microsoft::WRL::ComPtr;

namespace {
struct Apartment {
  HRESULT result = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
  ~Apartment() { if (SUCCEEDED(result)) CoUninitialize(); }
};

int Error(const char *step, HRESULT status, int code = 1) {
  std::fprintf(stderr, "%s: 0x%08lX\n", step,
               static_cast<unsigned long>(status));
  return code;
}

HRESULT QueueSilence(IAudioRenderClient *render, UINT32 frames) {
  BYTE *buffer = nullptr;
  const auto status = render->GetBuffer(frames, &buffer);
  if (FAILED(status)) return status;
  return render->ReleaseBuffer(frames, AUDCLNT_BUFFERFLAGS_SILENT);
}
}  // namespace

int main() {
  Apartment apartment;
  if (FAILED(apartment.result)) return Error("COM init", apartment.result);
  ComPtr<IMMDeviceEnumerator> devices;
  auto status = CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr,
      CLSCTX_INPROC_SERVER, IID_PPV_ARGS(devices.GetAddressOf()));
  if (FAILED(status)) return Error("audio enumeration", status);
  ComPtr<IMMDevice> endpoint;
  status = devices->GetDefaultAudioEndpoint(eRender, eMultimedia,
                                            endpoint.GetAddressOf());
  if (FAILED(status)) return Error("default playback endpoint unavailable", status, 3);
  ComPtr<IAudioClient> stream;
  status = endpoint->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr,
      reinterpret_cast<void **>(stream.GetAddressOf()));
  if (FAILED(status)) return Error("activate audio client", status);
  WAVEFORMATEX *format_pointer = nullptr;
  status = stream->GetMixFormat(&format_pointer);
  if (FAILED(status)) return Error("get mix format", status);
  const std::unique_ptr<WAVEFORMATEX, decltype(&CoTaskMemFree)>
      format(format_pointer, CoTaskMemFree);
  status = stream->Initialize(AUDCLNT_SHAREMODE_SHARED, 0, 3000000, 0,
                               format.get(), nullptr);
  if (FAILED(status)) return Error("initialize shared playback", status);
  ComPtr<IAudioRenderClient> render;
  status = stream->GetService(IID_PPV_ARGS(render.GetAddressOf()));
  if (FAILED(status)) return Error("get render service", status);
  UINT32 frames = 0;
  status = stream->GetBufferSize(&frames);
  if (FAILED(status) || !frames) return Error("get buffer capacity", status);
  status = QueueSilence(render.Get(), frames);
  if (FAILED(status)) return Error("prime first stream", status);
  status = stream->Start();
  if (FAILED(status)) return Error("start first stream", status);
  UINT32 pending = 0;
  const auto pending_status = stream->GetCurrentPadding(&pending);
  status = stream->Stop();
  if (FAILED(status)) return Error("stop first stream", status);
  if (FAILED(pending_status) || !pending)
    return Error("no pending frames observed; stop result inconclusive", pending_status, 4);
  status = stream->Reset();
  if (FAILED(status)) return Error("flush stopped stream", status);
  UINT32 after_reset = 1;
  status = stream->GetCurrentPadding(&after_reset);
  if (FAILED(status) || after_reset) return Error("old audio was not flushed", status);

  const auto short_packet = frames > 1 ? frames / 2 : frames;
  status = QueueSilence(render.Get(), short_packet);
  if (FAILED(status)) return Error("prime retry", status);
  status = stream->Start();
  if (FAILED(status)) return Error("start retry", status);
  UINT32 retry_pending = short_packet;
  for (int attempts = 0; attempts < 150; ++attempts) {
    status = stream->GetCurrentPadding(&retry_pending);
    if (FAILED(status) || !retry_pending) break;
    Sleep(10);
  }
  const auto stopped = stream->Stop();
  if (FAILED(stopped)) return Error("stop retry stream", stopped);
  if (FAILED(status) || retry_pending) return Error("retry did not finish", status);
  status = stream->Reset();
  if (FAILED(status)) return Error("flush retry stream", status);
  std::printf("PASS: Stop flushed %u queued silent frames; fresh stream drained.\n", pending);
  return 0;
}
