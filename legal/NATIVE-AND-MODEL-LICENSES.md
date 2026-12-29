# Native libraries, models and voices: licence inventory

Security and legal sweep, Dec 9 2026. "Confirmed" means read from the artifact's own POM or licence file on this machine. "To confirm" means taken from the project's public page and not yet checked against the exact artifact; each needs its licence text copied into assets/haley/ before release.

## Gradle libraries (android/app)
| Component | Version | Licence | Status |
|---|---|---|---|
| dev.rikka.shizuku:api | 13.1.0 | MIT | Confirmed (POM) |
| com.microsoft.onnxruntime:onnxruntime-android | 1.26.0 | MIT | Confirmed (POM) |
| com.github.MuntashirAkon:sun-security-android | 1.1 | GPL-2.0 (OpenJDK code, Classpath exception expected) | POM says GPL-2.0; exception to confirm |
| com.github.MuntashirAkon:libadb-android | 3.1.1 | POM says "Other"; project page lists GPL-3.0-or-later or Apache-2.0 | To confirm |
| com.google.zxing:core | 3.5.3 | Apache-2.0 | To confirm |
| me.zhanghai.android.libarchive:library | 1.1.6 | Apache-2.0 (libarchive itself BSD-2) | To confirm |
| org.conscrypt:conscrypt-android | 2.5.3 | Apache-2.0 | To confirm |
| org.eclipse.jgit | 5.13.5 | EDL-1.0 (BSD-3) | To confirm |
| speech-2.0.3.aar (offline voice runtime) | 2.0.3 | Apache-2.0 if it is the sherpa-onnx build | To confirm |

## Bundled native code and models
| Component | Licence | Status |
|---|---|---|
| Office engine: LibreOffice core and the Collabora Online editor, built for Haley from Collabora's cp-26.04.6-4 (commit be92144d0a4c68008152345708016caae83c8cc4), with NSS, NSPR and the other libraries listed in its notices | MPL-2.0 and the other applicable upstream component licences | Full MPL-2.0 text and notices in the bundle (assets/license.html), shown in the app under "Office engine" (assets/haley/license_office_engine.txt). Source: https://github.com/CollaboraOnline/online.mirror/tree/cp-26.04.6-4 (also gerrit.collaboraoffice.com/online); build recipe in the Haley source download |
| Office module Java code (engine-office, engine-pdf), the PDF bridge liboopdf.so and the adapted build scripts, from Libreon commit 27614bb | GPL-3.0-or-later | android/haley-office/LICENSE; https://github.com/jainiakhil/Libreon |
| PDFium chromium/8100 (libpdfium.so, bblanchon/pdfium-binaries) | BSD-3-Clause and Apache-2.0 | Licence files in the source download; https://pdfium.googlesource.com/pdfium/ |
| Stable Audio Open Small, DiT and Oobleck | Stability AI Community License | Notice in assets/haley/license_stable_audio.txt |
| stable-audio.cpp / sa3 runtime | see assets/haley/license_sa3_cpp.txt | Present |
| QuickJS-ng (code runner) | MIT | Present (license_quickjs_ng.txt) |
| T5 base encoder | Apache-2.0 | To confirm, notice missing |
| SDXS image model (haley-sdxs-q4_0.gguf) | CreativeML OpenRAIL++-M (use restrictions pass on) | Notice in assets/haley/license_models.txt (Dec 9) |
| Piper voice en_US amy medium | piper-voices repo MIT; dataset Mycroft mimic3-voices (dataset licence to confirm) | Notice in assets/haley/license_models.txt (Dec 9) |
| Kokoro voice | Apache-2.0 (training data includes CC BY audio) | Notice in assets/haley/license_models.txt (Dec 9) |
| Speech recognition (voice/asr), Zipformer LibriSpeech, plus Silero VAD | Apache-2.0; Silero VAD MIT | Notice in assets/haley/license_models.txt (Dec 9) |
| ACE-Step song runtime (libhaley_song) | Apache-2.0 upstream | To confirm, notice missing |
| Chat model and vision model | To confirm per model | Notice missing |
| FFmpeg via ffmpeg_kit_flutter_new | LGPL-3.0 build required | To confirm it is the LGPL build |

## Findings
- L-2: the model and voice bundles on this machine carry no licence or model-card files. Each bundle should get a NOTICE file at build-input time, and the About card's licence page should list it. (Open.)
- L-1 (owner): GPL-3 for Haley decides whether shizuku_api (GPL-3) and sun-security-android (GPL-2) can ship as they are.

Dec 9: wake spotter (Zipformer KWS, Apache-2.0), M2M100 418M (MIT), all-MiniLM-L6-v2 (Apache-2.0) and eSpeak NG data (GPL-3.0) are also in assets/haley/license_models.txt.

## Sound recognition (optional)
k2-fsa/sherpa-onnx-zipformer-small-audio-tagging-2024-04-15, revision c24f9d0f.
Model card https://huggingface.co/k2-fsa/sherpa-onnx-zipformer-small-audio-tagging-2024-04-15 declares Apache-2.0.
Existing sherpa-onnx runtime (speech-2.0.3.aar). No new runtime download.
Official project https://github.com/k2-fsa/sherpa-onnx. Apache-2.0 https://www.apache.org/licenses/LICENSE-2.0
Model SHA256 69304b8a1b96bbe6b7d16c24079f0732c65faf3568a14cb82a8238c709afe76c
Labels SHA256 cdd1049833c4b86127c2773ac0d14a2754b6a6d0d1798002ed5c66e699708429
Plan-next 40a217b owns provisioning. Verify packaged notices and AudioSet label attribution before release.
