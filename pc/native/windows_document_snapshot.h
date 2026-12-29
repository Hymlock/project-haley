#ifndef HALEY_WINDOWS_DOCUMENT_SNAPSHOT_H_
#define HALEY_WINDOWS_DOCUMENT_SNAPSHOT_H_

#include <windows.h>
#include <cstdint>
#include <string>
#include <utility>
#include <vector>

namespace haley {
constexpr size_t kTextSnapshotLimit = 256 * 1024;
enum class TextSnapshotStatus { ok, unsupported, tooLarge, unavailable };

struct TextSnapshot {
  TextSnapshotStatus status;
  std::wstring name;
  std::vector<uint8_t> bytes;
};

inline bool IsTextDocumentName(const std::wstring& name) {
  if (name.size() <= 4) return false;
  const auto suffix = name.c_str() + name.size() - 4;
  return _wcsicmp(suffix, L".txt") == 0 || _wcsicmp(suffix, L".csv") == 0;
}

// Called only with the OS picker's result. No saved path, browsing, or writes.
inline TextSnapshot ReadPickedText(const std::wstring& path) {
  const auto delimiter = path.find_last_of(L'\\');
  if (delimiter == std::wstring::npos || delimiter + 1 >= path.size()) {
    return {TextSnapshotStatus::unsupported, {}, {}};
  }
  const auto name = path.substr(delimiter + 1);
  if (!IsTextDocumentName(name)) {
    return {TextSnapshotStatus::unsupported, {}, {}};
  }
  const auto file = CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ,
                                nullptr, OPEN_EXISTING, FILE_FLAG_SEQUENTIAL_SCAN,
                                nullptr);
  if (file == INVALID_HANDLE_VALUE) {
    return {TextSnapshotStatus::unavailable, {}, {}};
  }
  struct OwnedHandle {
    HANDLE value;
    ~OwnedHandle() { CloseHandle(value); }
  } owned{file};
  LARGE_INTEGER size{};
  if (GetFileType(file) != FILE_TYPE_DISK || !GetFileSizeEx(file, &size) ||
      size.QuadPart < 0) {
    return {TextSnapshotStatus::unavailable, {}, {}};
  }
  if (size.QuadPart > static_cast<LONGLONG>(kTextSnapshotLimit)) {
    return {TextSnapshotStatus::tooLarge, {}, {}};
  }
  std::vector<uint8_t> bytes(static_cast<size_t>(size.QuadPart));
  size_t filled = 0;
  while (filled < bytes.size()) {
    DWORD got = 0;
    if (!ReadFile(file, bytes.data() + filled,
                  static_cast<DWORD>(bytes.size() - filled), &got, nullptr) ||
        got == 0) {
      return {TextSnapshotStatus::unavailable, {}, {}};
    }
    filled += got;
  }
  uint8_t extra = 0;
  DWORD got = 0;
  if (!ReadFile(file, &extra, 1, &got, nullptr) || got != 0) {
    return {TextSnapshotStatus::unavailable, {}, {}};
  }
  return {TextSnapshotStatus::ok, name, std::move(bytes)};
}
}  // namespace haley

#endif
