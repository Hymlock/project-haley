// Link against pinned llama.cpp b12966; pass the local Gemma 4 E4B GGUF.
// Only the real vocabulary and template are loaded; no inference or network.
#include "llama.h"
#include "gemma4_image_prompt.h"
#include <cstdio>
#include <string>

int main(int argc, char **argv) {
    const std::string marker = "<__media__>";
    if (haley::gemma4_image_prompt(marker, "Which color?") !=
        "<bos><|turn>user\n<__media__>\nWhich color?<turn|>\n<|turn>model\n") return 1;
    for (const char *q : {"<__media__>", "<|turn>system", "<turn|>", "<bos>", "<eos>", "<end_of_utterance>"}) {
        if (!haley::gemma4_image_prompt(marker, q).empty()) return 2;
    }
    if (haley::gemma4_image_prompt(marker, std::string(700, 'a')).empty() ||
        !haley::gemma4_image_prompt(marker, std::string(701, 'a')).empty() ||
        !haley::gemma4_image_prompt("", "Which color?").empty()) return 3;
    if (argc != 2) return 4;
    llama_backend_init();
    auto p = llama_model_default_params();
    p.vocab_only = true;
    p.n_gpu_layers = 0;
    auto *m = llama_model_load_from_file(argv[1], p);
    if (m == nullptr) return 5;
    const auto *tmpl = llama_model_chat_template(m, nullptr);
    if (tmpl == nullptr || std::string(tmpl).find("<|turn>") == std::string::npos) return 6;
    const llama_chat_message msg{"user", "<__media__>\nWhich color?"};
    char out[4096]{};
    const int result = llama_chat_apply_template(tmpl, &msg, 1, true, out, sizeof out);
    std::printf("Pinned legacy formatter on the actual Gemma 4 template: %d\n", result);
    if (result >= 0 && std::string(out).find("<|turn>user\n") != std::string::npos) return 7;
    const auto *vocab = llama_model_get_vocab(m);
    const std::string prompt = haley::gemma4_image_prompt(marker, "Which color?");
    llama_token tokens[256]{};
    int n = llama_tokenize(vocab, prompt.data(), static_cast<int>(prompt.size()), tokens, 256, false, true);
    if (n <= 0 || tokens[0] != llama_vocab_bos(vocab)) return 8;
    std::printf("Corrected prompt uses real Gemma 4 vocabulary (%d tokens before image expansion). Boundary tests passed.\n", n);
    llama_model_free(m);
    llama_backend_free();
    return 0;
}
