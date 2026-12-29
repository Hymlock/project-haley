#pragma once
#include <array>
#include <cstddef>
#include <cstdint>

// Greedy decoding can lock into a short cycle ("a_a_a_a...") and burn the whole
// token budget. This watches the recent tokens and names the one token that
// would continue such a cycle, so the caller can forbid it for the next pick.
// It never touches normal output: nothing is banned until a cycle of period
// 1..4 has already repeated (4 times for a single token, 3 times otherwise).
class RepeatGuard {
    static constexpr std::size_t kSize = 32;
    std::array<int32_t, kSize> recent{};
    std::size_t count = 0;
    constexpr int32_t back(std::size_t i) const { return recent[(count - 1 - i) % kSize]; }
public:
    constexpr void accept(int32_t token) { recent[count % kSize] = token; ++count; }
    // True when `out` holds the token that would extend a detected cycle.
    constexpr bool banned(int32_t &out) const {
        for (std::size_t period = 1; period <= 4; ++period) {
            const std::size_t repeats = period == 1 ? 4 : 3;
            const std::size_t need = period * repeats;
            if (count < need || need > kSize) continue;
            bool cycle = true;
            for (std::size_t i = period; i < need && cycle; ++i) cycle = back(i) == back(i - period);
            if (cycle) { out = back(period - 1); return true; }
        }
        return false;
    }
};

namespace repeat_guard_checks {
constexpr int32_t run(const int32_t *tokens, std::size_t n) {
    RepeatGuard g;
    for (std::size_t i = 0; i < n; ++i) g.accept(tokens[i]);
    int32_t t = -1;
    return g.banned(t) ? t : -1;
}
constexpr int32_t single[]{9, 7, 7, 7, 7};
constexpr int32_t three[]{9, 7, 7, 7};
constexpr int32_t pair[]{1, 5, 6, 5, 6, 5, 6};           // "_a_a_a": next would be 5
constexpr int32_t pairTwice[]{1, 5, 6, 5, 6};
constexpr int32_t json[]{1, 2, 3, 2, 4, 2, 5, 2, 6, 2};  // shared punctuation, no cycle
constexpr int32_t triple[]{1, 2, 3, 1, 2, 3, 1, 2, 3};
static_assert(run(single, 5) == 7);
static_assert(run(three, 4) == -1);
static_assert(run(pair, 7) == 5);
static_assert(run(pairTwice, 5) == -1);
static_assert(run(json, 10) == -1);
static_assert(run(triple, 9) == 1);
}
