#include "windows_model_setup.h"

#include <array>
#include <cderr.h>
#include <commdlg.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <string>
#include <variant>

#include "../../native/windows_local_model_file.h"
#include "../../native/windows_document_snapshot.h"
#include "utils.h"

namespace {
constexpr wchar_t kSettings[] = L"Software\\Haley\\WindowsPreview";
constexpr wchar_t kModelLocation[] = L"LocalModelLocation";
constexpr size_t kMaxPath = 240;

std::wstring FromUtf8(const std::string& value) {
  if (value.empty() || value.size() > 4 * kMaxPath ||
      value.find('\0') != std::string::npos) {
    return {};
  }
  const auto n = static_cast<int>(value.size());
  const int count = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS,
                                        value.data(), n, nullptr, 0);
  if (count <= 0 || count > static_cast<int>(kMaxPath)) return {};
  std::wstring path(static_cast<size_t>(count), L'\0');
  if (MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS,
                          value.data(), n, path.data(), count) != count) {
    return {};
  }
  return path;
}

bool AcceptableLocalModel(const std::wstring& path) {
  if (path.size() < 9 || path.size() > kMaxPath || path[1] != L':' ||
      path[2] != L'\\' ||
      !((path[0] >= L'A' && path[0] <= L'Z') ||
        (path[0] >= L'a' && path[0] <= L'z')) ||
      _wcsicmp(path.c_str() + path.size() - 5, L".gguf") != 0) {
    return false;
  }
  if (path.find_first_of(L"<>\"/|?*:", 3) != std::wstring::npos) return false;
  for (const auto ch : path) {
    if (ch < 32) return false;
  }
  for (size_t from = 3; from < path.size();) {
    const size_t next = path.find(L'\\', from);
    const size_t end = next == std::wstring::npos ? path.size() : next;
    if (end == from || path[end - 1] == L'.' || path[end - 1] == L' ') {
      return false;
    }
    from = end + 1;
  }
  const auto drive = GetDriveTypeW(path.substr(0, 3).c_str());
  if (drive != DRIVE_FIXED && drive != DRIVE_REMOVABLE) return false;
  return haley::IsUsableLocalModelAttributes(GetFileAttributesW(path.c_str()));
}
}  // namespace

void RegisterWindowsModelSetup(flutter::BinaryMessenger* messenger, HWND owner) {
  flutter::MethodChannel<flutter::EncodableValue> channel(
      messenger, "com.projecthaley/windows_model_setup",
      &flutter::StandardMethodCodec::GetInstance());
  channel.SetMethodCallHandler([owner](const auto& call, auto result) {
    const bool document = call.method_name() == "pickTextDocument";
    if (call.method_name() == "pick" || document) {
      // The model and document use the same owner-initiated Windows chooser.
      if (document && call.arguments() &&
          !std::holds_alternative<std::monostate>(*call.arguments())) {
        result->Error("document_picker_unavailable");
        return;
      }
      std::array<wchar_t, MAX_PATH> buffer{};
      OPENFILENAMEW picker{};
      picker.lStructSize = static_cast<DWORD>(sizeof(picker));
      picker.hwndOwner = owner;
      picker.lpstrFile = buffer.data();
      picker.nMaxFile = static_cast<DWORD>(buffer.size());
      picker.lpstrTitle = document ? L"Open a text or CSV document"
                                   : L"Choose a local Haley model";
      picker.lpstrFilter = document ? L"Text or CSV document\0*.txt;*.csv\0"
                                    : L"GGUF model (*.gguf)\0*.gguf\0";
      picker.nFilterIndex = 1;
      picker.Flags = OFN_EXPLORER | OFN_FILEMUSTEXIST | OFN_PATHMUSTEXIST |
                     OFN_NOCHANGEDIR | OFN_DONTADDTORECENT | OFN_NODEREFERENCELINKS;
      if (!GetOpenFileNameW(&picker)) {
        const auto error = CommDlgExtendedError();
        if (!error) {
          result->Success();  // Owner cancelled. No side effects.
        } else if (error == FNERR_BUFFERTOOSMALL) {
          result->Error(document ? "document_picker_unavailable" : "model_path_too_long");
        } else {
          result->Error(document ? "document_picker_unavailable" : "picker_unavailable");
        }
        return;
      }
      const std::wstring selected(buffer.data());
      if (document) {
        const auto snapshot = haley::ReadPickedText(selected);
        if (snapshot.status != haley::TextSnapshotStatus::ok) {
          result->Error(snapshot.status == haley::TextSnapshotStatus::tooLarge
                            ? "document_too_large"
                            : snapshot.status == haley::TextSnapshotStatus::unsupported
                                ? "document_unsupported"
                                : "document_unavailable");
          return;
        }
        using V = flutter::EncodableValue;
        flutter::EncodableMap value{
            {V("name"), V(Utf8FromUtf16(snapshot.name.c_str()))},
            {V("bytes"), V(snapshot.bytes)},
        };
        result->Success(V(std::move(value)));
        return;
      }
      if (selected.size() > kMaxPath) {
        result->Error("model_path_too_long");
        return;
      }
      if (!AcceptableLocalModel(selected)) {
        result->Error("model_not_local");
        return;
      }
      const auto path = Utf8FromUtf16(buffer.data());
      if (path.empty()) {
        result->Error("model_not_local");
      } else {
        result->Success(flutter::EncodableValue(path));
      }
      return;
    }
    if (call.method_name() == "read") {
      std::array<wchar_t, MAX_PATH> buffer{};
      DWORD bytes = static_cast<DWORD>(sizeof(buffer));
      const auto status = RegGetValueW(HKEY_CURRENT_USER, kSettings,
          kModelLocation, RRF_RT_REG_SZ, nullptr, buffer.data(), &bytes);
      if (status == ERROR_FILE_NOT_FOUND || status == ERROR_PATH_NOT_FOUND) {
        result->Success();
      } else if (status != ERROR_SUCCESS || !AcceptableLocalModel(buffer.data())) {
        result->Error("saved_model_unavailable");
      } else {
        result->Success(flutter::EncodableValue(Utf8FromUtf16(buffer.data())));
      }
      return;
    }
    if (call.method_name() == "save") {
      const auto* value = call.arguments()
          ? std::get_if<std::string>(call.arguments()) : nullptr;
      const auto path = value ? FromUtf8(*value) : std::wstring{};
      if (!AcceptableLocalModel(path)) {
        result->Error("model_not_local");
        return;
      }
      // The Dart controller calls this only after successful model verification.
      // The preference is not an authorization to load bytes: the helper rechecks.
      const auto bytes = static_cast<DWORD>((path.size() + 1) * sizeof(wchar_t));
      if (RegSetKeyValueW(HKEY_CURRENT_USER, kSettings, kModelLocation,
                          REG_SZ, path.c_str(), bytes) != ERROR_SUCCESS) {
        result->Error("model_not_saved");
      } else {
        result->Success();
      }
      return;
    }
    result->NotImplemented();
  });
}
