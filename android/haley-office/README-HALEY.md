# haley-office

- From Libreon (https://github.com/jainiakhil/Libreon), commit 27614bb, GPL-3.0-or-later
  (LICENSE): the Java modules `engine-office` and `engine-pdf`, the PDF bridge `liboopdf.so`
  (source in `src/main/cpp-reference`, built for each phone type) and the build scripts,
  adapted.
- The Office engine (LibreOffice core and the Collabora Online editor) is built for Haley from
  Collabora's tag cp-26.04.6-4, commit be92144d0a4c68008152345708016caae83c8cc4
  (https://github.com/CollaboraOnline/online.mirror/tree/cp-26.04.6-4, also
  gerrit.collaboraoffice.com/online), under MPL-2.0 and the other applicable upstream component
  licences. Its full licence text and notices are in
  the bundle's `assets/license.html`; the build recipe is in the Haley source download.
- `libpdfium.so` is PDFium chromium/8100 from bblanchon/pdfium-binaries (BSD-3-Clause and
  Apache-2.0).

The bundle named by `-PhaleyOfficeBundle` holds `jniLibs/<abi>/` (17 libraries), `assets/`
and MANIFEST.json, which lists every library's size and SHA-256; the build checks each one.

Haley changes, marked "Haley:" in the code:
- OfficeProtocol/Service/Client/Document: `uno()` (one plain `.uno:` command into the live
  document; macros and script URLs refused), `saveAs()` (a copy in a chosen format, original
  untouched) and `ownerInput` (the owner's own page input; the voice takeover signal).

Because this module is GPL-3.0, an APK that includes it is GPL-3.0 as a whole. The owner
shares Haley only privately or free; whoever receives the APK must be able to get its source.
