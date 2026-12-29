// Haley's software echo canceller and noise suppressor: WebRTC's AudioProcessing (AEC3, noise
// suppression, high-pass) from the freedesktop webrtc-audio-processing 1.3 release, linked
// statically. The far-end (reference) signal is what HaleyApm feeds: everything the phone plays
// when the owner allowed that, otherwise Haley's own speech. The microphone is cleaned in 10 ms
// frames before recognition.
#include <jni.h>
#include <mutex>

#include "modules/audio_processing/include/audio_processing.h"

namespace {
struct Apm {
  rtc::scoped_refptr<webrtc::AudioProcessing> apm;
  int captureRate;
};
}  // namespace

extern "C" {

JNIEXPORT jlong JNICALL Java_com_local_haley_agent_HaleyApm_nativeCreate(JNIEnv*, jclass, jint captureRate,
                                                                          jboolean echo, jboolean noise) {
  auto* a = new Apm();
  a->captureRate = captureRate;
  a->apm = webrtc::AudioProcessingBuilder().Create();
  if (!a->apm) {
    delete a;
    return 0;
  }
  webrtc::AudioProcessing::Config c;
  c.pipeline.maximum_internal_processing_rate = 48000;
  c.echo_canceller.enabled = echo;
  c.echo_canceller.mobile_mode = false;  // AEC3, not the old mobile canceller
  c.noise_suppression.enabled = noise;
  c.noise_suppression.level = webrtc::AudioProcessing::Config::NoiseSuppression::kHigh;
  c.high_pass_filter.enabled = true;
  c.gain_controller1.enabled = false;  // no automatic gain (owner, Dec 11)
  c.gain_controller2.enabled = false;
  a->apm->ApplyConfig(c);
  a->apm->Initialize();
  return reinterpret_cast<jlong>(a);
}

// Haley's speech, 10 ms at [rate] (rate / 100 samples), as it is handed to the speaker.
JNIEXPORT jint JNICALL Java_com_local_haley_agent_HaleyApm_nativeRender(JNIEnv* env, jclass, jlong h, jshortArray pcm,
                                                                         jint offset, jint rate) {
  auto* a = reinterpret_cast<Apm*>(h);
  if (!a) return -1;
  const int n = rate / 100;
  if (n <= 0 || n > 480 || offset < 0 || env->GetArrayLength(pcm) < offset + n) return -2;
  jshort* p = env->GetShortArrayElements(pcm, nullptr);
  webrtc::StreamConfig cfg(rate, 1);
  int16_t out[480];
  int r = a->apm->ProcessReverseStream(reinterpret_cast<int16_t*>(p) + offset, cfg, cfg, out);
  env->ReleaseShortArrayElements(pcm, p, JNI_ABORT);
  return r;
}

// The microphone, 10 ms at the capture rate, cleaned in place.
JNIEXPORT jint JNICALL Java_com_local_haley_agent_HaleyApm_nativeCapture(JNIEnv* env, jclass, jlong h, jshortArray pcm,
                                                                          jint offset, jint delayMs) {
  auto* a = reinterpret_cast<Apm*>(h);
  if (!a) return -1;
  const int n = a->captureRate / 100;
  if (offset < 0 || env->GetArrayLength(pcm) < offset + n) return -2;
  jshort* p = env->GetShortArrayElements(pcm, nullptr);
  webrtc::StreamConfig cfg(a->captureRate, 1);
  a->apm->set_stream_delay_ms(delayMs);
  int16_t* frame = reinterpret_cast<int16_t*>(p) + offset;
  int r = a->apm->ProcessStream(frame, cfg, cfg, frame);
  env->ReleaseShortArrayElements(pcm, p, 0);
  return r;
}

JNIEXPORT void JNICALL Java_com_local_haley_agent_HaleyApm_nativeDestroy(JNIEnv*, jclass, jlong h) {
  delete reinterpret_cast<Apm*>(h);
}

}  // extern "C"
