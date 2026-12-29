#pragma once

#include <string>
#include <string_view>

namespace haley {

// Gemma 4's one-user-turn format. This is the same format Haley uses
// for Gemma text and audio; the linked legacy llama chat formatter only
// handles earlier Gemma templates. mtmd expands the one image marker.
inline std::string gemma4_image_prompt(std::string_view marker, std::string_view question) {
    if (marker.empty() || question.size() > 700 ||
        question.find(marker) != std::string_view::npos ||
        question.find("<|") != std::string_view::npos ||
        question.find("|>") != std::string_view::npos ||
        question.find("<bos>") != std::string_view::npos ||
        question.find("<eos>") != std::string_view::npos ||
        question.find("<end_of_utterance>") != std::string_view::npos) return {};
    std::string prompt = "<bos><|turn>user\n";
    prompt.append(marker);
    prompt.append("\n");
    prompt.append(question);
    prompt.append("<turn|>\n<|turn>model\n");
    return prompt;
}

} // namespace haley
