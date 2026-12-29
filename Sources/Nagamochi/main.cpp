#include "llama.h"

#include <iostream>
#include <string>

// One bounded request over stdin. Only a complete generation reaches stdout.
int main(int argc, char **argv) {
    std::string prompt;
    if (argc != 2 || !std::getline(std::cin, prompt) || prompt.empty() || prompt.size() > 512) return 1;

    llama_log_set([](ggml_log_level, const char *, void *) {}, nullptr);
    llama_backend_init();
    auto params = llama_model_default_params();
    params.n_gpu_layers = 0;
    auto *model = llama_model_load_from_file(argv[1], params);
    if (!model) return 1;
    const auto *vocab = llama_model_get_vocab(model);
    llama_token tokens[512];
    int count = llama_tokenize(vocab, prompt.data(), prompt.size(), tokens, 512, true, true);
    if (count <= 0) return 1;

    auto options = llama_context_default_params();
    options.n_ctx = 1024;
    options.n_threads = options.n_threads_batch = 4;
    auto *context = llama_init_from_model(model, options);
    if (!context) return 1;
    auto *sampler = llama_sampler_init_greedy();
    std::string result;
    for (int i = 0; i < 160; ++i) {
        if (llama_decode(context, llama_batch_get_one(tokens, count)) != 0) return 1;
        auto token = llama_sampler_sample(sampler, context, -1);
        if (llama_vocab_is_eog(vocab, token)) {
            std::cout << result;
            return 0;
        }
        char piece[64];
        int length = llama_token_to_piece(vocab, token, piece, sizeof(piece), 0, false);
        if (length <= 0 || result.size() + length > 512) return 1;
        result.append(piece, length);
        tokens[0] = token;
        count = 1;
    }
    return 1;
}
