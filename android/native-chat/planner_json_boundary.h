#pragma once
#include <array>
#include <cstddef>
#include <string_view>

// Streaming boundary only; the native JSON parser validates the complete object.
class PlannerJsonBoundary {
    std::array<char, 32> closes{};
    std::size_t depth = 0;
    bool started = false, quoted = false, escaped = false, failed = false;
public:
    // Offset into this piece immediately after the first whole top-level object.
    constexpr std::size_t append(std::string_view piece) {
        if (failed) return 0;
        for (std::size_t i=0; i<piece.size(); ++i) {
            const char c = piece[i];
            if (!started) {
                if (c == ' ' || c == '\t' || c == '\r' || c == '\n') continue;
                if (c != '{') { failed = true; return 0; }
                started = true;
            }
            if (quoted) {
                if (escaped) escaped = false;
                else if (c == '\\') escaped = true;
                else if (c == '"') quoted = false;
                continue;
            }
            if (c == '"') quoted = true;
            else if (c == '{' || c == '[') {
                if (depth == closes.size()) { failed = true; return 0; }
                closes[depth++] = c == '{' ? '}' : ']';
            } else if (c == '}' || c == ']') {
                if (depth == 0 || closes[--depth] != c) { failed = true; return 0; }
                if (depth == 0) { failed = true; return i + 1; }
            }
        }
        return 0;
    }
};

namespace planner_json_test {
static_assert([]{
    PlannerJsonBoundary b;
    return b.append("  {\"action\":\"edit\",\"params\":{\"v\":\"[}\\") == 0 &&
           b.append("\"!\"},\"a\":[0,{}]}tail") == 16;
}(), "quoted delimiters, escape across tokens, nested arrays and trailing text");
static_assert([]{
    PlannerJsonBoundary b;
    return b.append("{\"x\":[1}") == 0 && b.append("]}") == 0;
}(), "mismatched delimiters must not trigger an early stop");
static_assert([]{
    PlannerJsonBoundary b;
    return b.append("prefix {\"action\":\"done\"}") == 0;
}(), "do not stop early on prefixed or fenced output");
}
