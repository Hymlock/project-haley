// Minimal Windows pipe adapter for the pinned llama.cpp engine.
#include "llama.h"
#include "windows_local_model_file.h"
#include <windows.h>
#include <bcrypt.h>
#include <fcntl.h>
#include <io.h>
#include <array>
#include <cstdio>
#include <memory>
#include <string>
#include <string_view>
#include <vector>

namespace {
constexpr int kInput = 4096;
constexpr int kReply = 16384;
constexpr int kContext = 2048;
constexpr int kGenerate = 128;

std::string utf8_path(const wchar_t * path) {
    const int n = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, path, -1,
                                      nullptr, 0, nullptr, nullptr);
    if (n <= 1) return {};
    std::string out(n, '\0');
    if (!WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, path, -1,
                             out.data(), n, nullptr, nullptr)) return {};
    out.pop_back();
    return out;
}
// Existing external Fast Reflex model. Keep the verified file open with only
// read sharing until inference finishes so it cannot be changed underneath us.
constexpr LONGLONG kWeightBytes = 2497281120LL;
constexpr std::array<UCHAR, 32> kWeightSha256 = {
    0x36, 0x05, 0x80, 0x3b, 0x98, 0x2c, 0xb6, 0x4a,
    0xea, 0xd4, 0x4f, 0x6c, 0x1b, 0x2a, 0xe3, 0x6e,
    0x3a, 0xcd, 0xb4, 0x1d, 0x8e, 0x46, 0xc8, 0xa9,
    0x4c, 0x65, 0x33, 0xbc, 0x4c, 0x67, 0xe5, 0x97,
};
struct ModelFile {
    HANDLE handle;
    ~ModelFile() { if (handle != INVALID_HANDLE_VALUE) CloseHandle(handle); }

    // Transfer ownership once. The stream keeps the hashed handle alive
    // while llama borrows it for parsing and memory mapping.
    FILE * take_stream() {
        LARGE_INTEGER zero{};
        if (!SetFilePointerEx(handle, zero, nullptr, FILE_BEGIN)) return nullptr;
        const int fd = _open_osfhandle(reinterpret_cast<intptr_t>(handle),
                                     _O_RDONLY | _O_BINARY | _O_NOINHERIT);
        if (fd == -1) return nullptr;
        handle = INVALID_HANDLE_VALUE;
        auto * stream = _fdopen(fd, "rb");
        if (!stream) _close(fd);
        return stream;
    }
};
ModelFile open_local_weights(const wchar_t * path) {
    // A restored path or command line is not proof of a local drive.
    if (!haley::IsDriveQualifiedModelPath(path)) {
        return ModelFile{INVALID_HANDLE_VALUE};
    }
    const wchar_t root[] = {path[0], L':', L'\\', L'\0'};
    const auto drive = GetDriveTypeW(root);
    if (drive != DRIVE_FIXED && drive != DRIVE_REMOVABLE) {
        return ModelFile{INVALID_HANDLE_VALUE};
    }
    // Refuse known placeholders before asking for read access. No-recall is a
    // second precaution; it is not a guarantee about every filesystem/provider.
    if (!haley::IsUsableLocalModelAttributes(GetFileAttributesW(path))) {
        return ModelFile{INVALID_HANDLE_VALUE};
    }
    HANDLE handle = CreateFileW(path, GENERIC_READ, FILE_SHARE_READ, nullptr,
        OPEN_EXISTING, FILE_FLAG_SEQUENTIAL_SCAN | FILE_FLAG_OPEN_REPARSE_POINT |
        FILE_FLAG_OPEN_NO_RECALL, nullptr);
    BY_HANDLE_FILE_INFORMATION info{};
    if (handle != INVALID_HANDLE_VALUE &&
        (!GetFileInformationByHandle(handle, &info) ||
         !haley::IsUsableLocalModelAttributes(info.dwFileAttributes))) {
        CloseHandle(handle);
        return ModelFile{INVALID_HANDLE_VALUE};
    }
    return ModelFile{handle};
}

struct Sha256 {
    BCRYPT_ALG_HANDLE algorithm = nullptr;
    BCRYPT_HASH_HANDLE hash = nullptr;
    ~Sha256() {
        if (hash) BCryptDestroyHash(hash);
        if (algorithm) BCryptCloseAlgorithmProvider(algorithm, 0);
    }
};

bool matches_weights(HANDLE file) {
    LARGE_INTEGER size{};
    if (file == INVALID_HANDLE_VALUE || GetFileType(file) != FILE_TYPE_DISK ||
        !GetFileSizeEx(file, &size) || size.QuadPart != kWeightBytes) return false;
    Sha256 sha;
    if (BCryptOpenAlgorithmProvider(&sha.algorithm, BCRYPT_SHA256_ALGORITHM, nullptr, 0) < 0 ||
        BCryptCreateHash(sha.algorithm, &sha.hash, nullptr, 0, nullptr, 0, 0) < 0) return false;
    std::vector<UCHAR> chunk(1024 * 1024);
    LONGLONG total = 0;
    for (;;) {
        DWORD bytes = 0;
        if (!ReadFile(file, chunk.data(), static_cast<DWORD>(chunk.size()), &bytes, nullptr)) return false;
        if (!bytes) break;
        total += bytes;
        if (total > kWeightBytes || BCryptHashData(sha.hash, chunk.data(), bytes, 0) < 0) return false;
    }
    std::array<UCHAR, 32> actual{};
    return total == kWeightBytes &&
           BCryptFinishHash(sha.hash, actual.data(), static_cast<ULONG>(actual.size()), 0) >= 0 &&
           actual == kWeightSha256;
}

struct Engine {
    Engine() { llama_backend_init(); }
    ~Engine() { llama_backend_free(); }
};
} // namespace

int wmain(int argc, wchar_t ** argv) {
    // Verification is a separate no-inference operation for model setup.
    const bool verify_only = argc == 3 && std::wstring_view(argv[1]) == L"--verify-model";
    if (!verify_only && argc != 2) return 2;
    const wchar_t * model_path = argv[verify_only ? 2 : 1];
    auto path = utf8_path(model_path);
    if (path.empty()) return 2;
    if (verify_only) {
        const auto weights = open_local_weights(model_path);
        return matches_weights(weights.handle) ? 0 : 3;
    }
    if (_isatty(_fileno(stdin)) || _isatty(_fileno(stdout)) ||
        _setmode(_fileno(stdin), _O_BINARY) == -1 ||
        _setmode(_fileno(stdout), _O_BINARY) == -1) return 2;
    std::array<char, kInput + 1> request{};
    const size_t n = std::fread(request.data(), 1, request.size(), stdin);
    if (std::ferror(stdin) || !std::feof(stdin) || n == 0 || n > kInput ||
        std::string_view(request.data(), n).find('\0') != std::string_view::npos ||
        !MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, request.data(),
                             static_cast<int>(n), nullptr, 0)) return 2;

    auto weights = open_local_weights(model_path);
    if (!matches_weights(weights.handle)) return 3;

    const std::unique_ptr<FILE, decltype(&std::fclose)> file(weights.take_stream(), std::fclose);
    if (!file) return 3;

    llama_log_set([](ggml_log_level, const char *, void *) {}, nullptr);
    Engine engine;
    auto mp = llama_model_default_params();
    mp.n_gpu_layers = 0;
    const std::unique_ptr<llama_model, decltype(&llama_model_free)> model(
        llama_model_load_from_file_ptr(file.get(), mp), llama_model_free);
    if (!model || llama_model_has_encoder(model.get())) return 3;
    const auto * vocab = llama_model_get_vocab(model.get());
    const auto * chat = llama_model_chat_template(model.get(), nullptr);
    if (!chat) return 3;
    const llama_chat_message message{"user", request.data()};
    std::array<char, kReply> formatted{};
    const int length = llama_chat_apply_template(chat, &message, 1, true,
                                                  formatted.data(), formatted.size());
    if (length <= 0 || length >= static_cast<int>(formatted.size())) return 3;
    std::array<llama_token, kContext> tokens{};
    const int count = llama_tokenize(vocab, formatted.data(), length,
                                     tokens.data(), tokens.size(), true, true);
    if (count <= 0 || count > kContext - kGenerate) return 3;

    auto cp = llama_context_default_params();
    cp.n_ctx = kContext;
    cp.n_batch = kContext;
    cp.n_threads = 4;
    cp.n_threads_batch = 4;
    const std::unique_ptr<llama_context, decltype(&llama_free)> ctx(
        llama_init_from_model(model.get(), cp), llama_free);
    if (!ctx || llama_decode(ctx.get(), llama_batch_get_one(tokens.data(), count))) return 4;
    const std::unique_ptr<llama_sampler, decltype(&llama_sampler_free)> sampler(
        llama_sampler_init_greedy(), llama_sampler_free);
    if (!sampler) return 4;
    std::string reply;
    for (int i = 0; i < kGenerate; ++i) {
        auto next = llama_sampler_sample(sampler.get(), ctx.get(), -1);
        if (llama_vocab_is_eog(vocab, next)) break;
        std::array<char, kReply> piece{};
        const int bytes = llama_token_to_piece(vocab, next, piece.data(), piece.size(), 0, false);
        if (bytes < 0 || static_cast<size_t>(bytes) > kReply - reply.size()) return 4;
        reply.append(piece.data(), bytes);
        if (i + 1 < kGenerate && llama_decode(ctx.get(), llama_batch_get_one(&next, 1))) return 4;
    }
    if (reply.empty() || !MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS,
                                               reply.data(), static_cast<int>(reply.size()),
                                               nullptr, 0)) return 4;
    return std::fwrite(reply.data(), 1, reply.size(), stdout) == reply.size() &&
           std::fflush(stdout) == 0 ? 0 : 5;
}
