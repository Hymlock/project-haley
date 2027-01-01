# Notice

Haley is based on Jarvis (PrivateAgent) by AbuZar Ansarii, https://github.com/AbuZar-Ansarii/Jarvis, used under the MIT License. Haley's own changes are under the GNU GPL v3 (see LICENSE).

## Jarvis (PrivateAgent) license

The upstream MIT License, copied verbatim from `assets/haley/license_jarvis_mit.txt`:

```
MIT License

Copyright (c) 2026 AbuZar Ansarii

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## Office editor

- The Office module's Java code, the PDF bridge (liboopdf.so) and its build scripts come from Libreon, https://github.com/jainiakhil/Libreon, commit 27614bb, GPL-3.0-or-later.
- The Office engine is built for Haley from Collabora's cp-26.04.6-4, commit be92144d0a4c68008152345708016caae83c8cc4 (https://github.com/CollaboraOnline/online.mirror/tree/cp-26.04.6-4, also gerrit.collaboraoffice.com/online), under MPL-2.0 and the other applicable upstream component licences. The full text and its notices are in the bundle's license.html (shown in the app under "Office engine"); the recipe is in the source download.
- libpdfium.so is bblanchon's PDFium chromium/8100 build (BSD-3-Clause and Apache-2.0).

## Other third-party notices

Notices for the Dart packages, native libraries and models Haley uses are in the `legal/` folder (`legal/DART-PACKAGE-LICENSES.md`, `legal/NATIVE-AND-MODEL-LICENSES.md`).
