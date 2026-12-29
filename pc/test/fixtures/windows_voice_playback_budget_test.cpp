#include "../../native/windows_voice_playback_budget.h"

using haley::PlaybackBudget;
using haley::PlaybackState;
using haley::kVoiceRate;

constexpr bool HealthyLongPlayback() {
  PlaybackBudget playback(40 * kVoiceRate);
  for (uint32_t second = 0; second < 40; ++second) {
    if (playback.Observe(second * 1000, second * kVoiceRate) !=
        PlaybackState::running) return false;
  }
  return playback.Observe(40000, 40 * kVoiceRate) == PlaybackState::finished;
}

constexpr bool StalledShortPlayback() {
  PlaybackBudget playback(8 * kVoiceRate);
  return playback.Observe(1000, kVoiceRate) == PlaybackState::running &&
         playback.Observe(3999, kVoiceRate) == PlaybackState::running &&
         playback.Observe(4000, kVoiceRate) == PlaybackState::stalled;
}

constexpr bool FiniteBudget() {
  PlaybackBudget playback(8 * kVoiceRate);
  for (uint32_t step = 0; step < 13; ++step) {
    if (playback.Observe(step * 1000, step) != PlaybackState::running) {
      return false;
    }
  }
  return playback.Observe(13000, 13) == PlaybackState::stalled;
}

static_assert(HealthyLongPlayback());
static_assert(StalledShortPlayback());
static_assert(FiniteBudget());
