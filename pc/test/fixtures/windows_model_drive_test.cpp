#include "../../native/windows_local_model_file.h"

static_assert(haley::IsDriveQualifiedModelPath(L"D:\\models\\model.gguf"));
static_assert(!haley::IsDriveQualifiedModelPath(L"D:model.gguf"));
static_assert(!haley::IsDriveQualifiedModelPath(L"D:\\model.gguf:alternate"));
static_assert(!haley::IsDriveQualifiedModelPath(L"\\\\server\\share\\model.gguf"));
static_assert(!haley::IsDriveQualifiedModelPath(L"\\\\?\\D:\\model.gguf"));