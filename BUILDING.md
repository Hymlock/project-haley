# Building Haley

This guide builds the two Android downloads from this repository on a Linux or Windows (WSL) build machine with the tools below: **Full** (arm64-v8a, every engine) and **Lite** (armeabi-v7a, no offline chat, picture, sound or song engine; Office included). [SOURCES.md](SOURCES.md) lists the native libraries with their source, version, licence and hash (the Office engine's source is a separate release archive); this file says how to put the pieces together. Haley itself is under the GNU GPL version 3 ([LICENSE](LICENSE)).

None of the external bundles (models, native engines, Office) download during the Gradle build; Gradle and `flutter pub get` still fetch their own dependencies. You fetch and stage each bundle yourself, and the build checks what it is given (sizes and SHA-256 hashes pinned in the Gradle files).

## 1. Tools

| Tool | Version used for 0.1.0-dev |
|---|---|
| Flutter SDK | 3.44.9 (stable; Dart 3.12). Engine revision `5a2a6a42cce67f965cf540fcecf616faca624aa1`. |
| JDK | 17 or newer (Java 17 target) |
| Android SDK | platform 36 (compile SDK 36, min SDK 26), build-tools for SDK 36 |
| Android Gradle Plugin / Kotlin | 9.0.1 / 2.3.20 (from `android/settings.gradle.kts`; the Gradle wrapper fetches Gradle itself) |
| Android NDK and CMake | 28.2.13676358 and 3.22.1 with Ninja (only to rebuild the non-Office native libraries, section 4; the Office engine's own recipe, in its source archive, uses NDK 29.0.14206865) |
| Meson | 1.6.1 (only to rebuild the echo canceller) |
| Python | 3.11 or newer (staging scripts; run them with `python -I`) |

Set `flutter.sdk=<your Flutter SDK>` and `sdk.dir=<your Android SDK>` in `android/local.properties` (git ignores it). Run `flutter pub get` once. Gradle verifies the Maven artifacts listed in `android/gradle/verification-metadata.xml`.

## 2. The build command

```
flutter pub get
cd android
./gradlew :app:assembleRelease -Ptarget-platform=android-arm64 \
  -PhaleyAbi=arm64-v8a -PhaleyComplete=true -PhaleyDocument=true -PhaleySite=hymlock.github.io \
  -Pdart-defines=SEFMRVlfUExBTk5FUl9USU1JTkc9dHJ1ZQ==,SEFMRVlfRElSRUNUX1NFVFRJTkdfUk9VVEVTPXRydWU=,SEFMRVlfTU9WRT10cnVl \
  -PhaleyVoiceBundle=<voice> -PhaleyWakeBundle=<wake> -PhaleyCodeBundle=<code> \
  -PhaleySoundTagBundle=<soundtag> -PhaleyOcrBundle=<ocr> \
  -PhaleyImageBundle=<image> -PhaleyAudioBundle=<audio> -PhaleyOfficeBundle=<office> \
  -PhaleyTranslation=true -PhaleyTranslationAssets=<translate>
```

The release downloads were built from a neutral source checkout path with Flutter 3.44.9 and Gradle 9.1.0 this way. Do not path-scrub compiled Dart code (libapp.so); a private path in that library stops the build instead. To match them exactly, Full also passes `-PhaleyKokoroBundle=<kokoro> -PhaleySongBundle=<song> -PhaleySemanticAssets=<semantic>` and Lite also passes `-PhaleySemanticAssets=<semantic>`; those are optional only for your own builds. The three `dart-defines` are base64 for `HALEY_PLANNER_TIMING=true`, `HALEY_DIRECT_SETTING_ROUTES=true` and `HALEY_MOVE=true`.

For Lite use `-Ptarget-platform=android-arm -PhaleyAbi=armeabi-v7a` and pass `-PhaleyOfficeBundle=<office>` with the armeabi-v7a Office bundle, but leave out the image, audio and song bundles (the build refuses them for 32-bit) and the two translation flags. Lite always carries ONNX Runtime and the Opus-MT translator, so it translates offline; its language packs are downloaded in the app, not bundled. The Full download bundles the M2M100 418M translator: `<translate>/translate/m2m100-418m/` must hold exactly its four files, with the encoder and decoder as `.onnx` (the build stages them as `.onnx.pack`; MIT, Xenova's ONNX conversion of facebook/m2m100_418M; sizes and SHA-256 pinned in `android/app/build.gradle.kts` and listed in SOURCES.md, section 4). Optional extras: `-PhaleySemanticAssets=<folder>` (MiniLM memory search), `-PhaleySongBundle=<song>` (Full only), `-PhaleyKokoroBundle=<kokoro>`. `-PhaleyScrubRoots=<folder>,<folder>` names extra build folders whose names the build overwrites in packaged native libraries other than libapp.so (SOURCES.md, section 1a).

A release build is signed with your own key: `android/keystore.properties` (or the file named by `-PhaleyKeystoreProperties`, or `~/HaleyKeys/keystore.properties`) gives `storeFile`, `keyAlias`, `storePassword` and `keyPassword`. There is no debug-key fallback. A release build also stops if any required bundle is missing, so a partial APK is never made by accident.

## 3. Staging the bundles

Each bundle is a folder. Paths below are inside that folder. The Gradle checks are in `android/app/build.gradle.kts` (and `android/haley-code`, `android/haley-office`). Models are data under their own licences (`legal/NATIVE-AND-MODEL-LICENSES.md`, `assets/haley/license_models.txt`); they are not part of Haley's source and do not come under its GPL.

### Voice (`-PhaleyVoiceBundle`, both downloads)
- `speech-2.0.3.aar`: the sherpa-onnx v2.0.3 GitHub release asset `sherpa-onnx-static-link-onnxruntime-2.0.3.aar`, renamed. SHA-256 `7744a3a8f08f017d59c2d8ed8d9b700345561f5abe9f4e06dc6eaef3a0b977b4`.
- `assets/voice/asr/`: the sherpa-onnx streaming Zipformer transducer (LibriSpeech, Apache-2.0) as `encoder.onnx`, `decoder.onnx`, `joiner.onnx`, `tokens.txt`, plus Silero VAD `silero_vad.onnx` (MIT). The files used for 0.1.0-dev have these SHA-256 hashes: encoder `5022b2eca5b19d1bc104fcf33e26bc32604b7df553cd2e1f62e31dc7b05e9c87`, decoder `780c63ee94c7cfa314211172e5d09b406c0da2beab5c40ea2f54cc95670b76a5`, joiner `abd5e30f3f16fc510605c6029dba33f10e4386bd75c5bdc30cf94076864db10d`, tokens `49e3c2646595fd907228b3c6787069658f67b17377c60aeb8619c4551b2316fb`, VAD `9e2449e1087496d8d4caba907f23e0bd3f78d91fa552479bb9c23ac09cbb1fd6`.
- `assets/voice/tts/espeak-ng-data/` (GPL-3.0-or-later, from https://github.com/espeak-ng/espeak-ng) for eSpeak's pronunciation data.

### Wake (`-PhaleyWakeBundle`, both downloads; needs the voice bundle)
- `assets/voice/kws/`: the sherpa-onnx Zipformer keyword spotter (GigaSpeech, Apache-2.0): `bpe.model` (`c8a2a0129c4ab8e463164c142f82d25649661b122c8cd0b7aab5c9e80b90ad24`), `tokens.txt` (`fd2ded4050a55d2b1578870ba8697d02371980217806b7558bd0a5cc60f3ba53`), `encoder.onnx` (`1e721676515bcd42a186979733981213c66c80db680e1cc582dfedf3be76e678`), `decoder.onnx` (`e40ff43297abe815e8898494c17e71bba2152d9d40fa3eb803f75d0f7533329a`), `joiner.onnx` (`eae9da0c7e1e6c6a3f4cc42d167899c388f6c6701b94cb96320e4f55df79624c`).
- `assets/voice/kws/keywords_custom_base.txt`: one line, `Q Q Q Q Q Q Q Q @HALEY_IGNORED` (a placeholder keyword the app replaces). `keywords.txt` lists the default wake phrases as BPE pieces, one per line, for example `▁HE Y ▁HA LE Y @HEY_HALEY` and `▁HA LE Y @HALEY`.
- `jniLibs/<abi>/libhaley_tokenizer.so`: copy it from `android/app/src/main/jniLibs/<abi>/`.

### Code runner (`-PhaleyCodeBundle`, both downloads)
- `jniLibs/<abi>/libhaley_code.so` and nothing else, one per ABI. Build it from QuickJS-ng (section 4). `android/haley-code/build.gradle.kts` pins the hash of each ABI's library (also in SOURCES.md); a library built on another machine can differ (at least in its folder strings), so update the pin for your own build.

### Sound tags (`-PhaleySoundTagBundle`, both downloads)
- `assets/voice/sound-tags/model.int8.onnx.pack`: `model.int8.onnx` from https://huggingface.co/k2-fsa/sherpa-onnx-zipformer-small-audio-tagging-2024-04-15 (revision c24f9d0f), renamed. SHA-256 `69304b8a1b96bbe6b7d16c24079f0732c65faf3568a14cb82a8238c709afe76c`.
- `assets/voice/sound-tags/class_labels_indices.csv` from the same repository. SHA-256 `cdd1049833c4b86127c2773ac0d14a2754b6a6d0d1798002ed5c66e699708429`.

### Text reader (`-PhaleyDocument=true -PhaleyOcrBundle`, both downloads)
Download the four PaddlePaddle repositories named in `tool/ocr/stage_ppocrv5.py` from Hugging Face, then run `python -I tool/ocr/stage_ppocrv5.py <downloads> <ocr>`. The script and Gradle both check every file's SHA-256.

### Pictures (`-PhaleyImageBundle`, Full)
- `assets/image/haley-sdxs-q4_0.gguf`: SDXS-512-0.9 (https://huggingface.co/IDKiro/sdxs-512-0.9, CreativeML OpenRAIL++-M) converted to a q4_0 GGUF for stable-diffusion.cpp. The build pins its size, 576,414,176 bytes.
- `jniLibs/arm64-v8a/libhaley_image.so` (and `libhaley_image_gpu.so`): copy them from `android/app/src/main/jniLibs/arm64-v8a/`.

### Sounds (`-PhaleyAudioBundle`, Full)
- `assets/neural-audio/`: `stable-audio-open-small-dit-0.3B-v1.0-Q4_K_M.gguf` (232,533,984 bytes), `stable-audio-open-small-oobleck-v1.0-Q4_K_M.gguf` (94,141,888 bytes) and `t5-base-encoder-0.1B-v1.0-Q4_K_M.gguf` (70,578,016 bytes): Stable Audio Open Small (Stability AI Community License) and the T5 base encoder (Apache-2.0), in the GGUF form sa3.cpp reads.
- `assets/legal/audio/LICENSE.md`, `LICENSE_T5.md`, `NOTICE`, `README.md`: the models' licence and notice files (the build refuses empty ones).
- `jniLibs/arm64-v8a/libhaley_audio.so`: built from sa3.cpp (section 4). The build pins its size, 1,346,776 bytes.

### Office (`-PhaleyOfficeBundle`, both downloads; Office editing needs Android 12 or newer and Android System WebView 98 or newer)
- Build the engine for each phone type from Collabora's tag `cp-26.04.6-4` (commit be92144d0a4c68008152345708016caae83c8cc4, on github.com/CollaboraOnline/online.mirror and gerrit.collaboraoffice.com/online). The complete recipe, patches, toolchain receipts and per-ABI build instructions are in the Office source archive on the release (`haley-0.1.0-dev-office-source.tar`, joined from its two parts; see `inputs/common/build-instructions/build-instructions/BUILD-OFFICE.md` inside). Do not extract an old prebuilt APK.
- PDF support uses PDFium `chromium/8100` (bblanchon prebuilt, non-V8) and Haley's `liboopdf` adapter, built from `android/haley-office/src/main/cpp-reference` with NDK 28.2.13676358 for android-26, Release.
- A bundle holds `jniLibs/<abi>/` with exactly the 17 libraries the module checks, `assets/` (it must have `assets/dist/cool.html` and `assets/unpack/`) and a `MANIFEST.json` at the top. [docs/office-bundle-MANIFEST.json](docs/office-bundle-MANIFEST.json) has both reviewed manifests under `abis`; save the object for your ABI (`abis.arm64-v8a` or `abis.armeabi-v7a`) as `MANIFEST.json`. Before packaging, Gradle checks every library against its size, SHA-256 and ELF type there. Release packaging then strips `liboopdf.so` with `llvm-strip --strip-unneeded`, so its size in the APK is smaller than in the bundle.
- For ARMv7, follow the corresponding-source ARMV7-BRIDGE-REBUILD.md supplement and its two ABI-only bridge patches; do not apply both the aggregate patch and its raw equivalents. ARM64 uses the original common recipe.

### Songs (`-PhaleySongBundle`, optional, Full)
- `jniLibs/arm64-v8a/libhaley_song.so` built from acestep.cpp (section 4), and `assets/legal/song/LICENSE`. The four ACE-Step 1.5 models are downloaded by the app, not bundled.

## 4. Rebuilding the native libraries

The release's source bundle has a `native-src/` folder with the upstream source archives and Haley patches for these libraries (the Office source is its own archive), listed in `native-src/SHA256SUMS`, and `haley-native-build.tar.gz` with the wrappers, build scripts and `BUILD.md` (exact CMake and Meson flags for each library).

1. Check the bundle: `cd native-src && sha256sum -c SHA256SUMS`.
2. Unpack a pinned source with its ggml submodule: `python -I tool/release/stage_native_source.py native-src <archive> <folder>`. It checks the archives against `SHA256SUMS` again and writes `<folder>/.haley-source` with the commit from the archive name. The archives have no `.git` folder; the build scripts in `haley-native-build` read `.haley-source` in place of `git rev-parse` and still refuse any other revision.
3. Apply Haley's patches where SOURCES.md names one: `stable-diffusion.cpp.patch` (GPU picture build) and `acestep.cpp.patch` (songs), with `git apply` or `patch -p1` inside the unpacked folder.
4. For the CMake wrappers, build with the flags in `BUILD.md`: Android toolchain from NDK 28.2.13676358, `-G Ninja -DANDROID_PLATFORM=26 -DANDROID_STL=c++_static -DCMAKE_BUILD_TYPE=Release`, then `llvm-strip --strip-unneeded`. The chat (`android/native-chat`) and picture (`android/native-image`) wrappers are in this repository. The echo canceller (`android/app/src/main/cpp/apm`) uses its own Meson recipe, and the Office engine its separate recipe (section 3).
5. Overwrite your build folder names: `python -I tool/release/scrub_native_paths.py <file.so>` (set `HALEY_SCRUB_ROOTS` to your build folders), then `--check`.

With the same toolchain and flags, your libraries should differ from the tracked ones mainly in those folder strings; other toolchains or settings can differ more. SOURCES.md, section 1a, records both hashes of each tracked library and the scrub that links them.

## 5. Tests

- Dart tests: `flutter test`, after `flutter pub get`.
- Plain-Java checks in `tool/` (`*Test.java`): compile the class under test from `android/app/src/main/java/com/local/haley/agent/` with its test, then run the test class, for example:

  ```
  javac --release 17 -Xlint:all -Werror -d build/qd android/app/src/main/java/com/local/haley/agent/HaleyQueueDock.java tool/HaleyQueueDockTest.java
  java -ea -cp build/qd com.local.haley.agent.HaleyQueueDockTest
  ```

  Some comments in the app's Java sources still name the PowerShell wrappers the developer used for this (`tool/verify_*.ps1`). Some developer-only PowerShell wrappers are not published; the equivalent host checks are described here.
- Wake-learning checks: `tool/HaleyWakeHouseholdTest.java` and `tool/HaleyWakeClipCodecTool.java` read recorded wake fixtures (`haley-use-fixture.bin`, `haley-use-checks.bin`) and the developer's Python checkers (`tool/wake-learning/`). Those are recordings and tooling from the developer's own PC and are not published, so these two checks cannot run from the public source. They are not part of the build, and nothing in the APK depends on them.
