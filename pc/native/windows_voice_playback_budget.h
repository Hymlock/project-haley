#pragma once

#include <cstdint>

namespace haley {

constexpr int kVoiceRate = 22050;
constexpr int kVoiceMaxFrames = 60 * kVoiceRate;

enum class PlaybackState { running, finished, stalled };

class PlaybackBudget {
 public:
  constexpr explicit PlaybackBudget(uint32_t frames)
      : frames_(frames), end_ms_((1000ULL * frames + kVoiceRate - 1) /
                                    kVoiceRate + 5000) {}

  constexpr PlaybackState Observe(uint64_t elapsed_ms, uint32_t rendered) {
    if (elapsed_ms >= end_ms_ || rendered < high_water_ || rendered > frames_) {
      return PlaybackState::stalled;
    }
    if (rendered == frames_) return PlaybackState::finished;
    if (rendered > high_water_) {
      high_water_ = rendered;
      last_progress_ms_ = elapsed_ms;
    }
    return elapsed_ms - last_progress_ms_ >= 3000 ? PlaybackState::stalled
                                                  : PlaybackState::running;
  }

 private:
  uint32_t frames_;
  uint64_t end_ms_;
  uint32_t high_water_ = 0;
  uint64_t last_progress_ms_ = 0;
};

}  // namespace haley
