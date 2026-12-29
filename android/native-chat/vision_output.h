#pragma once
#include <algorithm>
#include <string>

namespace haley {
constexpr size_t vision_bytes = 4096;

// Keep the existing context and cancellation deadline. Sample one extra
// token only to distinguish an exact-fit end marker from a clipped reply.
inline int vision_budget(int context, int past) {
    return std::clamp(context - past, 0, 256);
}

inline std::string partial_vision(std::string text) {
    // Token boundaries may split the last UTF-8 character.
    if (text.empty()) return {};
    auto start = text.size() - 1;
    while (start && (text[start] & 0xc0) == 0x80) --start;
    const unsigned char lead = text[start];
    const size_t width = lead < 128 ? 1 : lead < 224 ? 2 : lead < 240 ? 3 : 4;
    if (text.size() - start < width) text.resize(start);
    if (text.empty()) return {};
    return "The picture description was cut short. " + text;
}
}
