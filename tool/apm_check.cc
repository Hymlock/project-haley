// Checks the APM config Haley uses on synthetic sound: her speech as the reference (16 or 24 kHz),
// the microphone = delayed, quieter, filtered copy of it (+ owner's voice, + steady noise).
// Prints echo reduction (dB) with the owner silent, and how much of the owner's voice survives.
#include <cmath>
#include <cstdio>
#include <random>
#include <vector>
#include "modules/audio_processing/include/audio_processing.h"

static double voice(double t, int who) {  // a voiced, syllable-shaped signal
  double f0 = who == 0 ? 210 : 120, env = 0.5 + 0.5 * std::sin(2 * M_PI * (who == 0 ? 3.1 : 4.3) * t);
  double s = 0;
  for (int h = 1; h <= 12; h++) s += std::sin(2 * M_PI * f0 * h * t * (1 + 0.03 * std::sin(2 * M_PI * 0.7 * t))) / h;
  return 0.25 * env * env * s;
}

int main() {
  struct Case { int renderRate; int delayMs; double gain; bool owner; double noise; };
  Case cases[] = {{24000, 40, 0.5, false, 0}, {24000, 120, 0.8, false, 0}, {24000, 250, 0.3, false, 0.01},
                  {16000, 60, 0.6, false, 0.02}, {24000, 80, 0.6, true, 0}, {24000, 80, 0.6, true, 0.01},
                  {48000, 100, 0.7, false, 0.005}};
  for (auto& c : cases) {
    auto apm = webrtc::AudioProcessingBuilder().Create();
    webrtc::AudioProcessing::Config cfg;
    cfg.pipeline.maximum_internal_processing_rate = 48000;
    cfg.echo_canceller.enabled = true;
    cfg.echo_canceller.mobile_mode = false;
    cfg.noise_suppression.enabled = true;
    cfg.noise_suppression.level = webrtc::AudioProcessing::Config::NoiseSuppression::kHigh;
    cfg.high_pass_filter.enabled = true;
    cfg.gain_controller1.enabled = false;
    cfg.gain_controller2.enabled = false;
    apm->ApplyConfig(cfg);
    apm->Initialize();
    std::mt19937 rng(7);
    std::normal_distribution<double> n(0, 1);
    const int seconds = 12, rr = c.renderRate, rn = rr / 100, cn = 160;
    double echoIn = 0, echoOut = 0, ownerIn = 0, ownerOut = 0;
    double lp = 0;
    for (int f = 0; f < seconds * 100; f++) {
      int16_t r[480], ro[480], m[160];
      for (int i = 0; i < rn; i++) r[i] = (int16_t)(32767 * voice((f * rn + i) / (double)rr, 0));
      webrtc::StreamConfig rc(rr, 1), mc(16000, 1);
      apm->ProcessReverseStream(r, rc, rc, ro);
      double ownerPart[160];
      for (int i = 0; i < cn; i++) {
        double t = (f * cn + i) / 16000.0, te = t - c.delayMs / 1000.0;
        double e = te > 0 ? c.gain * voice(te, 0) : 0;
        lp = 0.7 * lp + 0.3 * e;  // a speaker and room colour it
        double o = c.owner && t > 6 ? voice(t, 1) : 0;
        ownerPart[i] = o;
        double x = lp + o + c.noise * n(rng);
        m[i] = (int16_t)std::max(-32768.0, std::min(32767.0, 32767 * x));
      }
      apm->set_stream_delay_ms(60);
      apm->ProcessStream(m, mc, mc, m);
      if (f >= 400) {  // after 4 s of adaptation
        for (int i = 0; i < cn; i++) {
          double y = m[i] / 32767.0, t = (f * cn + i) / 16000.0;
          if (!c.owner || t <= 6) { echoIn += lp * lp; echoOut += y * y; }
          else { ownerIn += ownerPart[i] * ownerPart[i]; ownerOut += y * y; }
        }
      }
    }
    std::printf("render %d Hz delay %3d ms gain %.1f noise %.3f: echo reduced %.1f dB%s",
                c.renderRate, c.delayMs, c.gain, c.noise, 10 * std::log10(echoIn / (echoOut + 1e-12)),
                c.owner ? "" : "\n");
    if (c.owner) std::printf("; owner over her: output/owner %.1f dB\n", 10 * std::log10((ownerOut + 1e-12) / ownerIn));
  }
}
