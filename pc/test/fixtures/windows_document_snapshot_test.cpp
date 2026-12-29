#include <cassert>
#include <string>
#include "windows_document_snapshot.h"

int wmain(int argc, wchar_t** argv) {
  assert(argc == 2);
  const std::wstring root(argv[1]);
  using haley::ReadPickedText;
  using S = haley::TextSnapshotStatus;
  const auto chosen = ReadPickedText(root + L"\\choice\\Sales.csv");
  assert(chosen.status == S::ok && chosen.name == L"Sales.csv");
  assert(std::string(chosen.bytes.begin(), chosen.bytes.end()) ==
         "Area,Sales\r\n\"North, East\",12\r\nSouth,9\r\n");
  const auto other = ReadPickedText(root + L"\\other\\Sales.csv");
  assert(other.status == S::ok && other.name == chosen.name);
  assert(other.bytes != chosen.bytes);
  assert(ReadPickedText(root + L"\\Oversized.txt").status == S::tooLarge);
  assert(ReadPickedText(root + L"\\Missing.csv").status == S::unavailable);
  assert(ReadPickedText(root + L"\\NotText.xlsx").status == S::unsupported);
  return 0;
}
