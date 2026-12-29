#ifndef HALEY_WINDOWS_LOCAL_MODEL_FILE_H_
#define HALEY_WINDOWS_LOCAL_MODEL_FILE_H_

#include <windows.h>
#include <string_view>

namespace haley {

constexpr bool IsDriveQualifiedModelPath(std::wstring_view path) {
  if (path.size() < 4 || path[1] != L':' || path[2] != L'\\') return false;
  const wchar_t drive = path[0];
  return ((drive >= L'A' && drive <= L'Z') ||
          (drive >= L'a' && drive <= L'z')) &&
         path.find(L':', 2) == std::wstring_view::npos;
}

// These attributes can be evaluated both before opening the model and on the
// opened handle. RECALL_ON_OPEN is directory-enumeration-only and aliases
// another attribute in other contexts, so it does not belong in this mask.
constexpr bool IsUsableLocalModelAttributes(DWORD attributes) {
  return attributes != INVALID_FILE_ATTRIBUTES &&
         !(attributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT |
                         FILE_ATTRIBUTE_OFFLINE |
                         FILE_ATTRIBUTE_RECALL_ON_DATA_ACCESS));
}

}  // namespace haley

#endif  // HALEY_WINDOWS_LOCAL_MODEL_FILE_H_
