#include "../../native/windows_local_model_file.h"

using haley::IsUsableLocalModelAttributes;
static_assert(IsUsableLocalModelAttributes(FILE_ATTRIBUTE_NORMAL));
static_assert(IsUsableLocalModelAttributes(FILE_ATTRIBUTE_ARCHIVE |
                                           FILE_ATTRIBUTE_READONLY));
static_assert(!IsUsableLocalModelAttributes(INVALID_FILE_ATTRIBUTES));
static_assert(!IsUsableLocalModelAttributes(FILE_ATTRIBUTE_DIRECTORY));
static_assert(!IsUsableLocalModelAttributes(FILE_ATTRIBUTE_REPARSE_POINT));
static_assert(!IsUsableLocalModelAttributes(FILE_ATTRIBUTE_OFFLINE));
static_assert(!IsUsableLocalModelAttributes(FILE_ATTRIBUTE_ARCHIVE |
                                            FILE_ATTRIBUTE_RECALL_ON_DATA_ACCESS));
