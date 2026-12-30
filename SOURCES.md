# Haley: native code and its Corresponding Source

Haley's own code is licensed under the GNU GPL version 3 only (GPL-3.0-only): `LICENSE` is the GPL v3 text and no "or any later version" grant is made. This file lists every native library (`.so`) that ships in the two Android downloads, where its source is, and how it was built:

- **Full**: arm64-v8a, every engine.
- **Lite**: armeabi-v7a, without local chat, picture, sound or song engines; includes the Office engine.

Both signed APKs were built from the neutral folder `/b/haley` (E:/b/haley on the build PC), so the compiled Dart code (`libapp.so`) holds no private build-machine folder name. Gradle strips debug symbols when it packages the app, and rewrites build-machine folder names in every other packaged `.so` (the `nativePathScrub` step in `android/app/build.gradle.kts`). It never rewrites `libapp.so`: rewriting that file broke the lookup of Haley's Dart plugins in an earlier build, so a private folder found in it stops the build instead. After packaging, every file in each release APK is searched for the build machine's private folders, and a match stops the build. The hashes below are of the files as Haley's build takes them in: the file tracked in the repository, the size or hash its build file pins, or the upstream artifact. They are not hashes of the stripped copies inside the APK. For the nine libraries tracked in the repository, section 1a gives three states: as built, as tracked after the path scrub, and how the one becomes the other.

Facts that could not be established are listed under **Unresolved** (section 5), not guessed.

How to rebuild from these sources, and how to stage the build inputs, is in [BUILDING.md](BUILDING.md). The source archives and patches named here are in the `native-src/` bundle, listed with their SHA-256 in `native-src/SHA256SUMS`. `haley-native-build.tar.gz` in that bundle holds the build wrappers and scripts that live outside the app repository, plus `BUILD.md`, which gives the exact CMake flags for each library.

Common toolchain for everything Haley builds itself: Android NDK 28.2.13676358, CMake 3.22.1 with Ninja, `ANDROID_PLATFORM=26`, `ANDROID_STL=c++_static`, `CMAKE_BUILD_TYPE=Release`, then `llvm-strip --strip-unneeded`.

## 1. Libraries Haley builds from source

| File(s) | APK | What it does | Upstream | Exact version | Licence (SPDX) | Haley patch | How it is built | SHA-256 (input file) |
|---|---|---|---|---|---|---|---|---|
| `libhaley_chat.so`, `libhaley_chat_dotprod.so`, `libhaley_chat_basic.so` | Full | Offline chat and vision (llama.cpp with mtmd) | llama.cpp, https://github.com/ggml-org/llama.cpp | Release tag `b12966`; source archive SHA-256 `df8820b5a0bfbb819b41aa3d1b71940db3d3462dca2a9d92f693aa5e9c9ffc24` (in bundle as `llama.cpp-b12966.tar.gz`). The tag points at commit `9a811bab3c4242226acfcdff4b75e64d590a1e0f`. | MIT | None to llama.cpp, which was checked file by file against the archive. Haley's JNI wrapper is `android/native-chat/` in the app repository. | `android/native-chat/CMakeLists.txt` with `-DHALEY_LLAMA_SOURCE=<llama.cpp-b12966>`. `libhaley_chat.so` adds `HALEY_CPU_ARCH` at its default (armv8.6-a+dotprod+i8mm) and the OpenCL backend (`-DHALEY_OPENCL_PREFIX`, with OpenCL-Headers and ICD-Loader v2026.05.29 at link time only). `_dotprod` adds `-DHALEY_CPU_ARCH=armv8.2-a+dotprod` and `_basic` adds `-DHALEY_CPU_ARCH=armv8-a`, neither with OpenCL. | Tracked, path-scrubbed: see section 1a |
| `libhaley_image.so`, `libhaley_image_gpu.so` | Full | Offline pictures (stable-diffusion.cpp) | stable-diffusion.cpp, https://github.com/leejet/stable-diffusion.cpp | Commit `90cab303d7a4c0ba9073393a9920f2976c4ad764` (`master-1186-90cab30`); ggml submodule `a30080c041b263044264b4dac3d043b3cdf6653b` | MIT | Yes, for the GPU build: a low-priority OpenCL context in ggml, `android/native-image/opencl-low-priority.patch` (the same as `stable-diffusion.cpp.patch` in the bundle). Both builds replace `ffmpeg_process.cpp` with `android/native-image/no_subprocess.cpp`. | `android/native-image/CMakeLists.txt` with `-DHALEY_SD_SOURCE=<source>`. The GPU build adds `-DSD_OPENCL=ON -DHALEY_IMAGE_NAME=haley_image_gpu` and the OpenCL headers and loader as above. | Tracked, path-scrubbed: see section 1a |
| `libhaley_tokenizer.so` | Full, Lite | SentencePiece tokenizer for the wake word and for translation | sentencepiece, https://github.com/google/sentencepiece | v0.2.1, commit `31646a467d2051eb904e0b45de3a73e91fe1c1e3`; archive SHA-256 `b4eb17e6bea5c9380ddd79d04d01d6aa5e280be8f3e3cef1f745a80e6d9451ce` | Apache-2.0. Bundled third_party code: protobuf-lite (BSD-3-Clause) and darts-clone (BSD-2-Clause). | None (checked against the archive). Wrapper: `translation/` in `haley-native-build`. | `translation/CMakeLists.txt` (`SPM_USE_BUILTIN_PROTOBUF=ON`, static) with `Build-TranslationNative.ps1`; armeabi-v7a is built the same way | Tracked, path-scrubbed: see section 1a |
| `libhaley_apm.so` | Full, Lite | Echo canceller and noise suppressor for the microphone (WebRTC AEC3 and NS) | webrtc-audio-processing, https://gitlab.freedesktop.org/pulseaudio/webrtc-audio-processing; abseil-cpp, https://github.com/abseil/abseil-cpp | webrtc-audio-processing v1.3 (tarball SHA-256 `4849f87157215a6b27c48adb1e7f6820048daf4df32a0ca87bc84d111a288e7c`); abseil-cpp 20230125.1 through Meson wrapdb `20230125.1-4` | BSD-3-Clause (webrtc-audio-processing); Apache-2.0 (abseil-cpp) | None (checked against the tarball). JNI glue: `android/app/src/main/cpp/apm/haley_apm.cc` in the app repository. | Meson 1.6.1, static release build, cross files `apm/android-arm64.ini` and `apm/android-armv7.ini`, then the clang++ link in `Build-ApmNative.ps1`. The script holds the arm64 link. armeabi-v7a: the same Meson build with `apm/android-armv7.ini` (recorded compile flags `-O3 -fPIC -mfpu=neon -DWEBRTC_ARCH_ARM -DWEBRTC_ARCH_ARM_V7 -DWEBRTC_HAS_NEON -DNDEBUG`, link args `-static-libstdc++`) and the same link with `armv7a-linux-androideabi26-clang++`; see BUILD.md in `haley-native-build`. The final v7a link command line itself was not recorded, but the kept unstripped output, stripped with `llvm-strip --strip-unneeded`, is byte-identical to the tracked file. | arm64 `063fa046bea0170a2608d161ae335277cee4a78096a08c31431c8119bccb7507`; v7a `26cbc106cddccc3aed629c39a7cf0fc6fccff354386729150a2be938f084906d` |
| `libhaley_code.so` | Full, Lite | Sandboxed JavaScript runner | QuickJS-ng, https://github.com/quickjs-ng/quickjs | v0.18.0, commit `d7215b0ad3fc2c562e8317fd9bca058fd4863804` | MIT | None. Wrapper: `code/` in `haley-native-build`, built without the libc, filesystem or system bindings. | `code/CMakeLists.txt` with `Build-CodeNative.ps1`; armeabi-v7a is built the same way | Not tracked in the repository. `android/haley-code/build.gradle.kts` pins arm64 `d5a2cd57a6e9de7713b58affa9f51373e9fe4d81a96818e25564f25f88cabee5` and v7a `03acbac085ea0b5a9221c46973d18222fd50af1793a3ddb28a455b8a7079a2c4` |
| `libhaley_audio.so` | Full | Offline sound effects and music (Stable Audio Open Small) | sa3.cpp, https://github.com/betweentwomidnights/sa3.cpp | Commit `89f8f2a2a3faf64a39bff9d2b58aa0ab5699c437` (`v0.2.8`); ggml submodule `4789417a650f598c3fa70cfe59f9544d15d81a7a` | MIT | None. Wrapper: `audio/` in `haley-native-build`. | `audio/CMakeLists.txt` (`SA3_STATIC=ON`, CPU backend) with `Build-AudioNative.ps1` | Not tracked in the repository. The build pins its size at 1,346,776 bytes. The staged file is `9c091b62cc371f1d0595a72b778924acb722beb3bf966c268af946a1a223dddd`. |
| `libhaley_song.so` | Full (optional `haleySongBundle`) | Offline songs with sung words (ACE-Step 1.5) | acestep.cpp, https://github.com/ServeurpersoCom/acestep.cpp | Commit `973517be024ff8b6bbd50e0adc9e308ab2ed71b3`; ggml submodule `ef4555b7aede4467a5de803b103615e0a5f30dd8` | MIT | Yes: memory changes in `src/gguf-weights.h`, `src/qwen3-lm.h` and `src/weight-ctx.h` (`acestep.cpp.patch` in the bundle). | `song/CMakeLists.txt` with `-DHALEY_ACE_SOURCE=<source> -DHALEY_ACE_COMMIT=973517b`, target `haley_song` (the upstream tools are compiled in, with `main` renamed). There is no build script. STL: static libc++ (the NDK default `c++_static`; the CMake cache has no `ANDROID_STL` entry, the link flags start with `-static-libstdc++`, NEEDED has no `libc++_shared.so`, and the `std::__ndk1` symbols are defined in the library). | Not tracked in the repository and not pinned by hash. The staged file (unstripped, 25,467,144 bytes) is `82f51ea2f45eb249270f315b1881a08d23fabcb8691a7efd271c7f5e30c6f9ac`. |
| `libapp.so` | Full, Lite (release builds) | Haley's own Dart code, compiled ahead of time | This repository | The tagged commit | GPL-3.0-only (Haley's own code; the Jarvis base it started from is MIT, see NOTICE.md) | — | `flutter build apk` | Built per release |

## 1a. The nine tracked libraries: as built, as tracked, and the path scrub

The compiler writes source-file names (for asserts and log lines) into these libraries, so a fresh build carries the build machine's folder names. Before the libraries were committed, those names were overwritten in place with neutral paths **of the same length**. No byte moves, so code, offsets and symbols are unchanged; only those strings differ. The as-built files are not published (they hold the folder names); their hashes are recorded so the step can be checked.

| File | Size (bytes) | SHA-256 as built | SHA-256 tracked in this repository (after the scrub) |
|---|---|---|---|
| `arm64-v8a/libhaley_chat.so` | 98,579,128 | `7b6d595ef15ad778b32473aac73f0f3ac544c18460a37545be9e480caebaf7b4` | `46d7cfc72bc141b71d1ffa4fcf99c7184c55de9bab11fbe61a480c059c241691` |
| `arm64-v8a/libhaley_chat_dotprod.so` | 87,384,160 | `7b0955ffdefcb2c5885892a037e552d587255d27109552694b790c690322bed0` | `72877d0b87b9a3759c2aa0899d632a48498146f6ee2a693e9caa1f40178307bc` |
| `arm64-v8a/libhaley_chat_basic.so` | 87,068,088 | `44405bb8f2396b2f356eae8e024fa3c6e5a5b7fc90e59c10553d3dde2c975354` | `1525bc2f11d38fc970ee8c5f56758eed88ae92a23671a7071a55505ded9ef8c0` |
| `arm64-v8a/libhaley_image.so` | 41,715,584 | `a5c93fddcc4ae790a2be0a176c67ac6e475258c1d40750dd4dc23e796f6e1a45` | `306a03c8dcda6ce4fce6261fba89311bd04c533676186721aac982f08dc27286` |
| `arm64-v8a/libhaley_image_gpu.so` | 45,640,272 | `d703b44b6e3b6a302a93a06882c6cf8d4df9ee807022446cf3028fc50c366c27` | `49c681283d01c41d4cf328215450a58ef6bd51c47068182953a02810e124240e` |
| `arm64-v8a/libhaley_tokenizer.so` | 1,922,576 | `8bde19086d4f9e1cccb5296b02f71202de6bbc7d991561df6eff7a6e65b40ab2` | `98ba245a3ee65bcdcaaecd8b6e0ac7cc85e59cfc22f458f16e86f2e18e84d94e` |
| `armeabi-v7a/libhaley_tokenizer.so` | 1,283,216 | `b7dd100d3cae776ae5ff5e1bccfbbf03b17c6daaf7787a87a44014522235a3a1` | `b8f692eee40adce93fac6463762d911f3e3e5d33bd3ef05c73cd020286503eb5` |
| `arm64-v8a/libhaley_apm.so` | 1,318,400 | same as tracked (no folder names in it) | `063fa046bea0170a2608d161ae335277cee4a78096a08c31431c8119bccb7507` |
| `armeabi-v7a/libhaley_apm.so` | 1,017,288 | same as tracked (no folder names in it) | `26cbc106cddccc3aed629c39a7cf0fc6fccff354386729150a2be938f084906d` |

All files are under `android/app/src/main/jniLibs/`. The as-built and tracked copies have the same size.

**The scrub, step by step.** Each rule replaces every occurrence of a byte string with a neutral string of exactly the same length (right-padded with `_`). Longer rules run first. The private side of each rule is described, not quoted, because it is the build machine's folder name:

1. `<build-scratch>/<job folder>` (the per-build scratch folders on the build PC) → `/b/haley/scratch` or `/b/haley/scratch/native`, padded with `_`.
2. `<home>/<worktree path>/<repository folder>` (a checkout under the build user's home) → `/b/haley/build/src/haley`, padded with `_` (in both `/` and `\` spellings).
3. `<private inputs folder>` → `/b/haley/private-inputs`; `<private work folder>` (on either data drive) → `/b/haley/private`.
4. `<home>` (the build user's home folder, 14 bytes; both `/` and `\` spellings) → `/b/haley/build`.

In 0.1.1-dev the three chat engines were rebuilt from the current `android/native-chat/chat.cpp` (llama.cpp `b12966`, unchanged) and scrubbed with the same rules. Applying these rules to the as-built files gives the tracked files byte for byte (checked for all seven changed files; the two APM files contain none of the strings). No other byte differs.

**For your own build.** [tool/release/scrub_native_paths.py](tool/release/scrub_native_paths.py) is the general form of the same step, and the Gradle build runs the same rule on every packaged `.so` except `libapp.so` (`nativePathScrub` in `android/app/build.gradle.kts`). Neither ever rewrites `libapp.so`; build from a neutral folder instead. Both take the folders from the machine they run on, never from the source: the home folder, plus the roots in `HALEY_SCRUB_ROOTS` (the script) or `-PhaleyScrubRoots` (Gradle), comma-separated, each replaced by `/b/` padded with `_`. Run `python -I tool/release/scrub_native_paths.py <file.so or folder>`, then `--check` to confirm that none is left. On the tracked files it finds nothing more to change. A library you rebuild will differ from the tracked one in exactly these strings, unless you build under the same folder names.

**In the APK.** Gradle strips each library (`llvm-strip`) when it packages the app, so the copies inside an APK differ again. Their hashes are in section 1b.

The original upstream Jarvis README is preserved unchanged at docs/upstream/README-jarvis.md (SHA-256 c22da6915429977391623d2e12c9f42f21ba44e7f4476cf107367f5a5f307669). It documents the upstream project, not current Haley release capabilities. See NOTICE.md for attribution.

## 1b. Native libraries as packaged in signed release APKs

Both signed APKs were built from private commit `6ecd300f43747f46a65b687580db5867c32189ec`; the public application source is commit `f915ed2cb7f2643b58ad1aae623b6e582cb93049` of the same code, which differs from it only by four comment lines that named people or review seats (in `HaleyOfficeBridge.kt`, two test files and `tool/check_native_fresh.py`). Full (arm64-v8a): 1,632,923,977 bytes, SHA-256 `a55bc142e30526526cfa13b7935bea94efaf37a986d1383a2990b55c405dcbcf`. Lite (armeabi-v7a): 476,640,580 bytes, SHA-256 `5f42e67cd75a6884b5a9ba4969b586fc19a7b6c3f3e8da44c858220f36a9cff1`. Both packages passed APK signature verification with one RSA4096 certificate SHA-256 `a523da433783b5e41801db3ffe64530a970a006a4eed816a41a4b79a0891ad5e`, package `com.hymlockgroves.haley`, versionName `0.1.1-dev`, versionCode 5, minSdk 26 and targetSdk 36. The 52 Full and 53 Lite entries below are measured from those exact signed APKs. Gradle may strip or path-scrub packaged libraries except libapp.so; this table gives the resulting bytes, not reconstructed source bundle hashes.

| APK | Entry | Size (bytes) | SHA-256 |
|---|---|---|---|
| Full | `lib/arm64-v8a/libandroidapp.so` | 7,538,656 | `5ef32b4fff9dbe4e86f9456ffe5dd042ac7b6a39ab1c8323a9b785e0dbf65b68` |
| Full | `lib/arm64-v8a/libapp.so` | 22,676,368 | `b3a023529ece4761a630f5ab22ea61f25976c837522dee3f696c004cd905a503` |
| Full | `lib/arm64-v8a/libarchive-jni.so` | 2,031,592 | `92332de41e661c2a5ce05df65c8a0a6367a99a2cb201e3b3eec7039c9cbc669e` |
| Full | `lib/arm64-v8a/libavcodec.so` | 23,856,608 | `84c2495f3b8988d4e5fca262110fd19d563cf634ea502369e1cc3bdc80f3978b` |
| Full | `lib/arm64-v8a/libavdevice.so` | 55,496 | `e539c01c325ab5d12a19587f03947d317a7f4d1a98a4ab63427f419d317f284c` |
| Full | `lib/arm64-v8a/libavfilter.so` | 11,103,968 | `f1ea3c0abcbb082cf6409560b8fea1995041592a85a961f64f2005b7a28dddac` |
| Full | `lib/arm64-v8a/libavformat.so` | 8,903,920 | `ef08257eb8c5319893acef01d7e6c484ae9b230ffdc5371229a5465a8b3b6102` |
| Full | `lib/arm64-v8a/libavutil.so` | 553,992 | `5d2abc691bdcc11db186ab343322fbc49292af5ba1ecec6df823c5af41b180aa` |
| Full | `lib/arm64-v8a/libc++_shared.so` | 1,374,336 | `c4c2fe5cbcb1fba0003a31fc7ab29a9bb12df6cc187ec45a806462540e83d93b` |
| Full | `lib/arm64-v8a/libconscrypt_jni.so` | 2,103,592 | `a1438ab9aea8fcbd78a57777055ab157c67518475c577a85266063d659ccd85a` |
| Full | `lib/arm64-v8a/libdartjni.so` | 131,400 | `304ec8b411e8a1447f6572cfd598f066e1cd04e4217570f06077c0459f057b06` |
| Full | `lib/arm64-v8a/libdatastore_shared_counter.so` | 7,112 | `d3e48717c9aa147e0ab21063ba0e8e0211cabf8bf40b222640829519edbf58e1` |
| Full | `lib/arm64-v8a/libffmpegkit.so` | 465,120 | `6d04511d127d61f505f0e78d6e298e127fcf25a39165a05f05141d30140ca02e` |
| Full | `lib/arm64-v8a/libffmpegkit_abidetect.so` | 37,728 | `49c9e58f2cf26672d5da31bfa81af6a0e9c82a388a2f18dfeb44123f97080a3b` |
| Full | `lib/arm64-v8a/libflutter.so` | 11,581,856 | `151099d0b73b3025d7545c8431af4d7f23bf3e7fe5767d9fec6323fa372ef743` |
| Full | `lib/arm64-v8a/libfreebl3.so` | 1,337,024 | `5654c0689f245793aa070272a0eda58e1ff8e2e58abbb7bfb6204fce86ff5c46` |
| Full | `lib/arm64-v8a/libhaley_apm.so` | 1,318,400 | `063fa046bea0170a2608d161ae335277cee4a78096a08c31431c8119bccb7507` |
| Full | `lib/arm64-v8a/libhaley_audio.so` | 1,346,776 | `fc5c469aea7aedceb5e53dfc7947f5a0219eced94ec106119318596dcbc996d3` |
| Full | `lib/arm64-v8a/libhaley_chat.so` | 13,091,888 | `9a8048881fa5c6976e77243f46d8c3711bad76dace8cd401d75e462923965782` |
| Full | `lib/arm64-v8a/libhaley_chat_basic.so` | 8,959,504 | `d24a13c2a1c093cc19b40507e82e90b4472f531a31b80bc019c67a6c2a8f8214` |
| Full | `lib/arm64-v8a/libhaley_chat_dotprod.so` | 8,995,488 | `f7a78661a710c8dbc82bf5e9ca39e7d2f98ed99ab88148a966c98e09c374f8e7` |
| Full | `lib/arm64-v8a/libhaley_code.so` | 1,298,168 | `d5a2cd57a6e9de7713b58affa9f51373e9fe4d81a96818e25564f25f88cabee5` |
| Full | `lib/arm64-v8a/libhaley_image.so` | 41,715,584 | `306a03c8dcda6ce4fce6261fba89311bd04c533676186721aac982f08dc27286` |
| Full | `lib/arm64-v8a/libhaley_image_gpu.so` | 45,640,272 | `49c681283d01c41d4cf328215450a58ef6bd51c47068182953a02810e124240e` |
| Full | `lib/arm64-v8a/libhaley_song.so` | 2,183,128 | `1c17146a1b83c6d1b36440886258acd7de115f5e24edb7174f90d2418c2d5f08` |
| Full | `lib/arm64-v8a/libhaley_tokenizer.so` | 1,922,576 | `98ba245a3ee65bcdcaaecd8b6e0ac7cc85e59cfc22f458f16e86f2e18e84d94e` |
| Full | `lib/arm64-v8a/libimage_processing_util_jni.so` | 32,544 | `f0e4611db0d6b68942d8ba6977519f3dd1cdbffa87b7fc16d8006696ba954af4` |
| Full | `lib/arm64-v8a/libiroh_ffi.so` | 12,831,624 | `51714c7179625374101d0639df3c946992c1ec3241c27ca4ce6a8074cd4240da` |
| Full | `lib/arm64-v8a/libjnidispatch.so` | 157,800 | `9ab9efaf62faa002c3b25edbb297ff589d8403e73d71707e459609b08932817f` |
| Full | `lib/arm64-v8a/liblo-native-code.so` | 162,719,024 | `5a9773195ef1588bdd1f42f060cb31f06f618e19670952c3c66a437969aca60d` |
| Full | `lib/arm64-v8a/libmediakitandroidhelper.so` | 386,696 | `ab55b1d34665dba8fa7a451e82c466ee71b9698e7da6c9a3cb68a7c0ee7610d4` |
| Full | `lib/arm64-v8a/libmpv.so` | 12,369,680 | `adf83fde58a9f6751ce6e83b9b187f651425d53ec0e20da04deb8dfb4aa775e1` |
| Full | `lib/arm64-v8a/libnspr4.so` | 349,000 | `2fe730285a4a196eca91325902ca21660855aa3b8cec478265e7ff64eb975c8e` |
| Full | `lib/arm64-v8a/libnss3.so` | 1,630,440 | `be8a1f09859a2fee27af002443dee3a5b2fa3dd9e288192b43b69172fc397562` |
| Full | `lib/arm64-v8a/libnssckbi.so` | 492,672 | `1a14f738366688e93550c1fec5761636463f7bab95e847045282f78aa6c646bb` |
| Full | `lib/arm64-v8a/libnssdbm3.so` | 198,048 | `7fe093e427b69cc8d02ea5d7257c1e1f8f9fb1df8cc7589463b9f1eac1966359` |
| Full | `lib/arm64-v8a/libnssutil3.so` | 239,704 | `ad36744810c6135ee9a32443f3e393e5a3f3bd66f4384075430aa1169e283c0a` |
| Full | `lib/arm64-v8a/libonnxruntime.so` | 27,408,600 | `49d4a3072ab673128235c61caffb3bb85437ef22f00b842eb25d53d3da6046cf` |
| Full | `lib/arm64-v8a/libonnxruntime4j_jni.so` | 83,208 | `04c1eadf2b12712b27734c40d78dc6fcb1620225f4f78e1d4d0cdf26fb737ec2` |
| Full | `lib/arm64-v8a/liboopdf.so` | 400,896 | `11fcf7f0eddd2e942043e8821deb8bd06fe8dc29236e4f5819e16a36cf897837` |
| Full | `lib/arm64-v8a/libpdfium.so` | 6,573,320 | `e6b7257b3905152dab64c79f7a4a570693e11ccb740e92e4d3b89c28df6fcbbb` |
| Full | `lib/arm64-v8a/libplc4.so` | 22,904 | `747b5c451d5023eb48b5b6779bb0fc37e47a8d18f33a52dcfc44d92edacc932c` |
| Full | `lib/arm64-v8a/libplds4.so` | 14,520 | `139d214a99092d6c8f734de6ca5028fa128ac394718f4601674b13821bf67d82` |
| Full | `lib/arm64-v8a/libsherpa-onnx-jni.so` | 24,914,464 | `ef745a6a58fb5c4825aa636ce1f976166da09f85026ccddefedc5423186fa1b5` |
| Full | `lib/arm64-v8a/libsmime3.so` | 237,696 | `7b6069acd8d8877fab4cee76016e7ca575300a12177746e1d8f51c74611261a0` |
| Full | `lib/arm64-v8a/libsoftokn3.so` | 469,176 | `76f641a19ede586247d946f0b17ef17ccb49c33bde52bf8c481bb4c43aa9b00a` |
| Full | `lib/arm64-v8a/libspake2.so` | 28,192 | `2c243f1aef14dedb6b289bf913858d9b7244fb783e5886c3b8ef286a20677d78` |
| Full | `lib/arm64-v8a/libsqlite3.so` | 1,243,160 | `4abdaa72e7db1bd77f1da6d928fa52ca6cf1e8283898ce94734ae514416d8510` |
| Full | `lib/arm64-v8a/libssl3.so` | 675,784 | `e4886538896b7ce51f4fbf880adb6123bb414bf2a21688ec4ba2584276e32f8a` |
| Full | `lib/arm64-v8a/libsurface_util_jni.so` | 4,896 | `6cb2eac3c68e6a82ce2a5ea5aba86749eb8c609914392e125f6cdfbc208992f8` |
| Full | `lib/arm64-v8a/libswresample.so` | 211,696 | `4475dabef6117afccf328d2198568d414ba19c61fc5150ec076af7770514060f` |
| Full | `lib/arm64-v8a/libswscale.so` | 534,816 | `3e9c0561c24eb602935d09c931b7b3c185679c3efa0ad823afee268018495a57` |
| Lite | `lib/armeabi-v7a/libandroidapp.so` | 5,566,656 | `635e45004216c931b51ce275e3411f9a40149fe66abf6b6d889c7d2ce407bf1f` |
| Lite | `lib/armeabi-v7a/libapp.so` | 25,264,716 | `dfa54289517c1fbefb1dc06ac90201986997963d76d74131c40f3b2c69d1df0e` |
| Lite | `lib/armeabi-v7a/libarchive-jni.so` | 1,580,400 | `d8168c8e2e82fd7795ba8e0631fd3ca6a7614dec36e9e168c77eac0e38628cb9` |
| Lite | `lib/armeabi-v7a/libavcodec.so` | 21,416,900 | `009004d3c8995e64b22122ab3e1f1ec36aa801bd5f802002726c5628a716bb7d` |
| Lite | `lib/armeabi-v7a/libavcodec_neon.so` | 26,112,620 | `de1d8aa19e046facb5ad5de76ed549f79877154b4bc69376ee5d9f7c506ea3c8` |
| Lite | `lib/armeabi-v7a/libavdevice.so` | 46,116 | `626aeefa8d5ffcbc54fe04b7d88bc677ef53b83c3e58b81428dbb18dcfb5d1c9` |
| Lite | `lib/armeabi-v7a/libavdevice_neon.so` | 46,564 | `83106b6558dbf2c2562dd0c20f8b94cfd0c70173b557feb0f1e4482c72177a57` |
| Lite | `lib/armeabi-v7a/libavfilter.so` | 10,079,440 | `6fb15d6b299927e4cdbc8ec20f59fa02d9705a1cef10c488c134177f8b2b949e` |
| Lite | `lib/armeabi-v7a/libavfilter_neon.so` | 10,169,668 | `4b1715d34e064b62351d67dc17e38ef0d756835f291aae5df6eaed1dde5fc1ea` |
| Lite | `lib/armeabi-v7a/libavformat.so` | 7,749,220 | `6edc8a2f0ba24618d5b1b8a35a22fb6c17e9c1c82f15667eb808b5611c0bd3a0` |
| Lite | `lib/armeabi-v7a/libavformat_neon.so` | 7,758,948 | `104fb142c3dc768cd15b6d24fcac98ebc91823dce1bf76fd2468e53d594ef547` |
| Lite | `lib/armeabi-v7a/libavutil.so` | 458,260 | `389d0cc6d96061893ed08f6ee24d3fea62089d187a7cf9406424af552173c422` |
| Lite | `lib/armeabi-v7a/libavutil_neon.so` | 455,204 | `aefa629cd15efb21f1ef8a91bc45028158f6c200b354ce9c48b3cea9e3ec8cdd` |
| Lite | `lib/armeabi-v7a/libc++_shared.so` | 963,028 | `af383654daf4cf0829615460419a180f84edd9d8bf51aa0f81ed0db811bf8491` |
| Lite | `lib/armeabi-v7a/libconscrypt_jni.so` | 1,284,028 | `2ac46582492376dc873f3847d451ba0e24362597389222b78481b8496141575e` |
| Lite | `lib/armeabi-v7a/libdartjni.so` | 81,600 | `f3b065d926add6e1a57f66e38b6f2b60a90a8658f30606aa5227a45ab40c3cc5` |
| Lite | `lib/armeabi-v7a/libdatastore_shared_counter.so` | 4,416 | `716c5d8d2cac8ca0edf65da8f139c7886b726ac79d542a14edeb94994ba6d3dc` |
| Lite | `lib/armeabi-v7a/libffmpegkit.so` | 462,300 | `e8c50834fa570ca38cdad4e0ed0596e2bce33f2a9c32ff7fe5829300f1f46327` |
| Lite | `lib/armeabi-v7a/libffmpegkit_abidetect.so` | 18,160 | `89a25651a229693f0bb0a3840ee70a54506c442cfd7fdfffc5879517f34fddf0` |
| Lite | `lib/armeabi-v7a/libffmpegkit_armv7a_neon.so` | 462,428 | `b4a40748298c67f34de39a3517cffc421f03cd62604d1c9fbd25262393c8cfbf` |
| Lite | `lib/armeabi-v7a/libflutter.so` | 8,453,804 | `71be6b5f88730a0a18d4887639ee941c982ed032f26cc2fdd8fea4671061e8a9` |
| Lite | `lib/armeabi-v7a/libfreebl3.so` | 979,840 | `3acdd1e79437767c48dd8af590c1a2c306ff372e110d36961db0f958e41d1790` |
| Lite | `lib/armeabi-v7a/libhaley_apm.so` | 1,017,288 | `26cbc106cddccc3aed629c39a7cf0fc6fccff354386729150a2be938f084906d` |
| Lite | `lib/armeabi-v7a/libhaley_code.so` | 887,496 | `03acbac085ea0b5a9221c46973d18222fd50af1793a3ddb28a455b8a7079a2c4` |
| Lite | `lib/armeabi-v7a/libhaley_tokenizer.so` | 1,283,216 | `b8f692eee40adce93fac6463762d911f3e3e5d33bd3ef05c73cd020286503eb5` |
| Lite | `lib/armeabi-v7a/libimage_processing_util_jni.so` | 24,448 | `7467e79ba28f412ce46f24dfae5a0479e0bd20b94d834963d1ac4fdb19e406c1` |
| Lite | `lib/armeabi-v7a/libiroh_ffi.so` | 8,936,756 | `da795d93534f487bdb585b37b1da561e97e0796aa2417352228092cc7c0ab035` |
| Lite | `lib/armeabi-v7a/libjnidispatch.so` | 112,248 | `2e3e023850269ef7ef67caab7d1fe976ee8c018a8beb95d47a7712314cac6b24` |
| Lite | `lib/armeabi-v7a/liblo-native-code.so` | 120,611,512 | `fb7b099ab6ccf5b906866a1168e0096c9320da211f5b2eb3cb34638ba1911ef9` |
| Lite | `lib/armeabi-v7a/libmediakitandroidhelper.so` | 286,812 | `506d0bc7775fe9888be6b6e889d8556ca0574dba65813866e2158cbf52a8c8b1` |
| Lite | `lib/armeabi-v7a/libmpv.so` | 11,746,532 | `8aa2b23d16d941a8d685b8eb995b1cb31677ed3e28c55c776954eb1618ab1a2e` |
| Lite | `lib/armeabi-v7a/libnspr4.so` | 208,388 | `4af077300c9065014eb733044c3f1d8992023e2d58a381a02827e4f985b9ad91` |
| Lite | `lib/armeabi-v7a/libnss3.so` | 978,120 | `9087f5b658e570ec9dc705e0ac8eb715a5dd539d5758eb541f5af0da90537587` |
| Lite | `lib/armeabi-v7a/libnssckbi.so` | 352,800 | `499c114549cad69a568e222fb1d30d74e5eca796e0e3601e5460ebe699ddacd1` |
| Lite | `lib/armeabi-v7a/libnssdbm3.so` | 106,676 | `d8135e28e8dc81989ddb70eb73de173627740b322e21f9be3c0b56fcb6db54e3` |
| Lite | `lib/armeabi-v7a/libnssutil3.so` | 149,064 | `eb6a50576c0370088ba2c2cbe33168df4ae4719b870f54d9ff6a81fcb0e571ad` |
| Lite | `lib/armeabi-v7a/libonnxruntime.so` | 19,502,724 | `12986c5bf1e946d500ba005ed6cfaf89991b9809acd72c1f07ef3f97777f9d55` |
| Lite | `lib/armeabi-v7a/libonnxruntime4j_jni.so` | 54,880 | `b7cb96b1e2db7620b2ca8a7c8b28c2506d1e1fa053a130e430551e720f7d916c` |
| Lite | `lib/armeabi-v7a/liboopdf.so` | 259,364 | `1ad1d6599c851fcbedb977727a6de67535faae1ca6fda0b69843c37c1945d16a` |
| Lite | `lib/armeabi-v7a/libpdfium.so` | 4,313,824 | `b763c1240904dd55b9b3fb40addc720d3d4540a0619665c9384cf6a5a0ea5f0f` |
| Lite | `lib/armeabi-v7a/libplc4.so` | 13,040 | `da20235263fe19bf14124e561fb56cf9bdbee2e50b277cc5bd6cc4aa0a3a7101` |
| Lite | `lib/armeabi-v7a/libplds4.so` | 8,444 | `da08a6d68a7b972c7190c3c40a99a89b4d780066097cdb641c9f002685dc20f0` |
| Lite | `lib/armeabi-v7a/libsherpa-onnx-jni.so` | 16,994,032 | `82e11562c966505839f2db2d3fe59060649a5a716943486e42e94d8c740953bf` |
| Lite | `lib/armeabi-v7a/libsmime3.so` | 136,296 | `e8c0c94cf79dc9445c54bd1e3d2ba7234493675979c72e626edbf917c0a5820a` |
| Lite | `lib/armeabi-v7a/libsoftokn3.so` | 266,096 | `5b6616c4d467d9b56ca57981b87723187914d7dbcb35eea4436a47d9763decd6` |
| Lite | `lib/armeabi-v7a/libspake2.so` | 28,888 | `55eaa46950873eb5f25690afb584e9e5a518ee5aa8f551e98cbba8f216fef34e` |
| Lite | `lib/armeabi-v7a/libsqlite3.so` | 700,396 | `f16a5e4b9140e26135508495e3fcb2161f4d33a1d5e2969d8d25f93e68bc3c1b` |
| Lite | `lib/armeabi-v7a/libssl3.so` | 439,884 | `45ba559aa0282fa447c610b035036c557d06580f0ea656eef1be162a93eaee82` |
| Lite | `lib/armeabi-v7a/libsurface_util_jni.so` | 3,460 | `ee762c748052666a20c3cffbffb8acef9a405b873d13fb1479cef63fff7aaea0` |
| Lite | `lib/armeabi-v7a/libswresample.so` | 209,540 | `03cae7f606bd2a61122777ad1a71fef4e079df7762cd17fc862b6d707a46edc7` |
| Lite | `lib/armeabi-v7a/libswresample_neon.so` | 211,888 | `bc094a25660a9eadd1e6302c48cc958532b13f86b74c3035c39fab4637ce3283` |
| Lite | `lib/armeabi-v7a/libswscale.so` | 505,020 | `0cdb466ff86d0025d104a1c6240a5400691cfeb7a096b0fdfc22d3a7b5f8fcd6` |
| Lite | `lib/armeabi-v7a/libswscale_neon.so` | 510,740 | `a943236113a678232389036fbe5673b4bd44839a880bd9365d86b49a33fb9fa8` |

## 1c. Corresponding source for the Office engine and integration

Office is source-built for both Android ABIs using CollaboraOnline `cp-26.04.6-4`, commit `be92144d0a4c68008152345708016caae83c8cc4`, and Libreon v1.0.1 recipe commit `27614bbcd4592d106bcdf0eaac88a3c9c33e3fbc`. The ARMv7 bridge fixes previously verified for Lite are retained: `arm-bridge-callvirtual.patch` SHA-256 `e4948fc9d5b7889b16abd679d2129260f69d77aae87ae89b0c115b459ca7fa80`, and `arm-bridge-cxa-exception.patch` SHA-256 `cc0f37ddb11e11c51cd3c255344d450657421abb2276f78de58f88276b9516fe`. ARM64 uses common changes only.

The 96-member Office integration archive is a snapshot taken at `23b8ded30a7466bcb97e267473dc0bd0623b071d`: 93 Git members byte-identical and three files with seven comment-only privacy rewrites. Against this release's public source, 90 of its 96 members are unchanged. Six differ because application work since then touched them: `HaleyOfficeBridge.kt`, `OfficeTypingView.kt` (the keyboard after Edit), `HaleyAssistantSessionService.java`, `haley_undo_doors.dart`, `jarvis_service.dart` and `test/haley_card_layer_wait_test.dart`; the complete public application source holds their current versions. The Office source archive itself is unchanged from 0.1.0-dev. Inner archive 677,220 bytes SHA-256 `d94b3dcd15f8c33bcc1d41f5c5987592d3166ec2308bfdfa68925a953de197e6`. Manifest and member ledger document original and distributed hashes. The complete separate app source includes the remaining application and tests.

The Office source is supplied as two exact consecutive volumes. Do not extract either part alone. The independently verified reconstructed, uncompressed tar is `haley-0.1.0-dev-office-source.tar`, 2,706,094,080 bytes, SHA-256 `d08b2164f83d640d810e594d9645e8ea3966eb394badfd78aa6c816063d4e3c4`.

| Release asset | Bytes | SHA-256 |
|---|---:|---|
| `haley-0.1.0-dev-office-source.tar.part001` | 1,800,000,000 | `709fc542b9001495a41ca2657d689d62590a10e2b027ce4ffcc927cc3afa7f84` |
| `haley-0.1.0-dev-office-source.tar.part002` | 906,094,080 | `031ee157276173988b99aa50e7e5bec2394e53ce13699a0365eb6563d480b684` |
| `haley-0.1.0-dev-office-source.INDEX.json` | 666 | `db72006373036cb7e40819638ccce7c000e41ede88aa9713a9849595adb49fdf` |
| `haley-0.1.0-dev-office-source.README-RECONSTRUCT.txt` | 986 | `2259476d3ef29528929d067374bd5f89e0dd5d2bc9e7a538283fe59bbc873bfd` |
| `haley-0.1.0-dev-office-source.SHA256SUMS.txt` | 216 | `0182f90b01d59e7672d17de9372307d3f976ea756cc783ce658048669c6d9dd5` |

Use the supplied reconstruction instructions and check both part hashes and the reconstructed archive's hash before extraction.

## 2. Upstream libraries and source-built Office engine

Except for the source-built Office libraries explicitly identified below, these are taken from upstream releases. Gradle checks the pinned artifacts or staged per-ABI Office bundle manifest, as applicable.

| File(s) | APK | What it does | Upstream artifact | Licence (SPDX) | Source | SHA-256 (artifact) |
|---|---|---|---|---|---|---|
| `libsherpa-onnx-jni.so` | Full, Lite | Offline speech recognition, wake word, voice and sound tags | sherpa-onnx v2.0.3 GitHub release asset `sherpa-onnx-static-link-onnxruntime-2.0.3.aar`, staged by the voice bundle as `speech-2.0.3.aar` | Apache-2.0 (ONNX Runtime linked in statically: MIT) | https://github.com/k2-fsa/sherpa-onnx, tag v2.0.3, commit `38016c6e0622e90bf417c35e8b47e0eb805af417`. **Mirrored in `native-src/`** as `sherpa-onnx-v2.0.3-38016c6e0622e90bf417c35e8b47e0eb805af417.tar.gz`. (Its CMake build fetches further permissively licensed dependencies and a prebuilt static ONNX Runtime; those are not mirrored.) | `7744a3a8f08f017d59c2d8ed8d9b700345561f5abe9f4e06dc6eaef3a0b977b4` |
| `libonnxruntime.so`, `libonnxruntime4j_jni.so` | Full, Lite | ONNX Runtime for OCR (PaddleOCR PP-OCRv5), translation, memory search and the trained wake word | `com.microsoft.onnxruntime:onnxruntime-android:1.26.0` (Maven Central) | MIT | https://github.com/microsoft/onnxruntime, tag v1.26.0 | `09c0780ae8d734ef2774bdf498b624729a855e6f9a8e488a0e7398a4e7396032` |
| `libffmpegkit.so`, `libffmpegkit_abidetect.so`, `libavcodec.so`, `libavdevice.so`, `libavfilter.so`, `libavformat.so`, `libavutil.so`, `libswresample.so`, `libswscale.so`; on Lite also the `*_neon.so` copies and `libffmpegkit_armv7a_neon.so` | Full, Lite | Audio and video editing | `com.antonkarpenko:ffmpeg-kit-full-gpl:2.3.0` (Maven Central), pulled in by the pub package `ffmpeg_kit_flutter_new` 5.0.0 | GPL-3.0-or-later as a whole: FFmpeg n8.1.3 configured with `--enable-gpl --enable-version3` (GPL-3.0-or-later); the FFmpegKit wrapper is LGPL-3.0-or-later. 47 external libraries are compiled in (and the AAR carries the NDK r29 `libc++_shared.so`), among them GPL-2.0-or-later x264, x265, Xvid, vid.stab and Rubber Band; the full list is in section 2a. | Built from https://github.com/sk3llo/ffmpeg-kit at commit `54e7d5839259507f5dff334e949392f40d2af1c1` (tag `android-apple-8.1.3` contains it), Android NDK r29 (29.0.14206865); the binaries were published from https://github.com/sk3llo/ffmpeg_kit_flutter_android, branch `full-gpl`, commit `fad26818ffb259c7ee12189a04a2909b3051f924`, released as 2.3.0 in commit `2c0a6f533bf2b10d664e5ed2288dc913d20546fa`. The FFmpeg version string in the shipped `libavcodec.so` is `n8.1.3` (Lavc 62.28.103); the configure line is quoted in section 2a. The Flutter plugin is https://github.com/sk3llo/ffmpeg_kit_flutter. **Mirrored in `native-src/`:** `ffmpeg-kit-54e7d5839259507f5dff334e949392f40d2af1c1.tar.gz` (build scripts, wrapper and the `saf:` protocol patch to FFmpeg), `ffmpeg-8.1.3.tar.xz` (from ffmpeg.org; the same tag object as the `arthenica/FFmpeg` tag `n8.1.3` the build used), every external library as `ffmpeg-kit-dep_*`, and the upstream licence notice as `ffmpeg-kit-full-gpl-2.3.0-NOTICE.txt`. | `42fd50cd5eb4d96402026979c6fe058622bad01977bfeeaedd7d3df32b0fc6b5` |
| `libmpv.so`, `libmediakitandroidhelper.so` | Full, Lite | Audio and video playback | `media_kit_libs_android_video` 1.3.8 (pub.dev). It downloads `default-<abi>.jar` from libmpv-android-video-build release v1.1.7 and checks the MD5 pinned in the plugin. LGPL-3.0-or-later as a whole: mpv is built with `-Dgpl=false` (LGPL-2.1-or-later) and links FFmpeg n6.0 statically, configured with `--disable-gpl --disable-nonfree --enable-version3` (LGPL-3.0-or-later). Also linked in: mbedtls 3.4.0 (Apache-2.0 OR GPL-2.0-or-later), dav1d 1.2.0 (BSD-2-Clause), libxml2 2.10.3 (MIT), libass 0.17.1 (ISC), FreeType 2.13.0 (FTL OR GPL-2.0-or-later), FriBidi 1.0.12 (LGPL-2.1-or-later), HarfBuzz 7.2.0 (MIT). `libmediakitandroidhelper.so` and the media_kit wrapper are MIT. | https://github.com/media-kit/libmpv-android-video-build, tag v1.1.7, commit `fe8c3ac1a91c09aa6fb1deccbc833f1bafa54768`, `default` flavour (`buildscripts/flavors/default.sh`, `scripts/mpv.sh`, versions in `include/depinfo.sh`, patches in `buildscripts/patches/`). mpv commit `78d43740f52db817d98bcf24fb30a76ab6fa13ff` with that repository's patch applied (the binary reports `mpv v0.36.0-549-g78d43740f5-dirty`); FFmpeg tag `n6.0` (commit `ea3d24bbe3c58b171e55fe2151fc7ffaca3ab3d2`) with its two patches; media-kit-android-helper commit `42054e5d479f39ccbb0ae604862e2bcaf59b74c2`. The `libmpv.so` in the arm64 jar matches the one Haley's build takes in. **Mirrored in `native-src/`:** `libmpv-android-video-build-v1.1.7-fe8c3ac1a91c09aa6fb1deccbc833f1bafa54768.tar.gz`, `mpv-78d43740f52db817d98bcf24fb30a76ab6fa13ff.tar.gz`, `ffmpeg-6.0.tar.xz` (ffmpeg.org release of tag n6.0), `media-kit-android-helper-42054e5d479f39ccbb0ae604862e2bcaf59b74c2.tar.gz`, and the linked libraries as `libmpv-dep_*` (section 2a). | arm64 jar `4363dfa5d3d415b91c1f16f6fb90c3fe59a77dfd3f9b824d2b24b492d6b09df9`; v7a jar `8ead114fc5a43348d89dc0eb8f41823e549b15115c29f73ee26973f973620995` |
| `liblo-native-code.so`, `libandroidapp.so`, `libc++_shared.so`, `libfreebl3.so`, `libnspr4.so`, `libnss3.so`, `libnssckbi.so`, `libnssdbm3.so`, `libnssutil3.so`, `libplc4.so`, `libplds4.so`, `libsmime3.so`, `libsoftokn3.so`, `libssl3.so`, `libsqlite3.so` | Full, Lite | Offline Office engine (LibreOffice core and Collabora Online) | Source-built separately per ABI from CollaboraOnline tag cp-26.04.6-4, commit be92144d0a4c68008152345708016caae83c8cc4, using Libreon v1.0.1 recipe and archived patches (plus two ARMv7-only bridge fixes for Lite); NDK 29.0.14206865, API31. Not extracted from an old APK. | MPL-2.0 (LibreOffice core / Collabora Office, NSS, NSPR); blessing (SQLite); Apache-2.0 WITH LLVM-exception (libc++); other component licences in the Office notices | Office corresponding-source archive: exact Collabora tree, recipe, patches, ABI build receipts and external source receipts. Libreon v1.0.1 commit 27614bbcd4592d106bcdf0eaac88a3c9c33e3fbc, upstream source included. | Per-ABI staged inputs in docs/office-bundle-MANIFEST.json; final signed APK hashes in section 1b |
| `libpdfium.so` | Full, Lite | PDF rendering | bblanchon PDFium chromium/8100, non-V8 publisher binaries pdfium-android-arm64.tgz and pdfium-android-arm.tgz | BSD-3-Clause AND Apache-2.0 | https://pdfium.googlesource.com/pdfium/ branch chromium/8100 head f51279699cb59754d1f49aef10eb8e825fe56532; publisher archives, source pointers and complete notices in separate Office source materials | Per-ABI staged input manifest; final signed APK hashes in section 1b |
| `liboopdf.so` | Full, Lite | PDF editing JNI over PDFium | Source-built for each ABI from Libreon v1.0.1 cpp-reference, NDK 28.2.13676358, Android API26, Release | GPL-3.0-or-later (Libreon) | android/haley-office/src/main/cpp-reference, Libreon commit 27614bbcd4592d106bcdf0eaac88a3c9c33e3fbc; both build receipts in Office corresponding-source materials | Per-ABI staged input hashes differ from stripped APK copy; final signed APK hashes in section 1b |
| `libiroh_ffi.so` | Full, Lite | Encrypted link between the PC and the phone | `computer.iroh:iroh-android:1.2.0` (Maven) | MIT OR Apache-2.0 | https://github.com/n0-computer/iroh-ffi (the POM's `scm`), tag v1.2.0, commit `66a8d619a4d791d458d582f312df6e0ab42bc541`; the library carries `iroh-1.4.1`, `iroh-relay-1.4.1` and `uniffi_core-0.31.2`, as that tag's `Cargo.lock` pins. **Mirrored in `native-src/`** as `iroh-ffi-v1.2.0-66a8d619a4d791d458d582f312df6e0ab42bc541.tar.gz` (Rust crates come from crates.io as `Cargo.lock` pins). | in the AAR: arm64 `51714c7179625374101d0639df3c946992c1ec3241c27ca4ce6a8074cd4240da`, v7a `da795d93534f487bdb585b37b1da561e97e0796aa2417352228092cc7c0ab035` |
| `libjnidispatch.so` | Full, Lite | JNA, used by the iroh bindings | `net.java.dev.jna:jna:5.15.0` (aar) | LGPL-2.1-or-later OR Apache-2.0 | https://github.com/java-native-access/jna, tag 5.15.0 | `3ca530b982fa7a31f060fc532c986a92beade90ce605c8df20a18a8b9ce85f8b` |
| `libarchive-jni.so` | Full, Lite | Archive reading in the file engine | `me.zhanghai.android.libarchive:library:1.1.6` | Apache-2.0 (wrapper) AND BSD-2-Clause (libarchive 3.8.1) AND Zlib (zlib 1.3.0.1-motley) AND bzip2-1.0.6 (bzip2 1.0.8) AND 0BSD (xz/liblzma 5.8.1) AND BSD-2-Clause (lz4 1.10.0) AND BSD-3-Clause (zstd 1.5.7) AND Apache-2.0 (Mbed TLS 2.28.10, used for hashes and encryption). No OpenSSL, expat, libxml2 or LZO. | https://github.com/zhanghai/libarchive-android (the POM's `scm`), tag v1.1.6 (`d3ee9c47`), with its submodules libarchive `9525f90c`, bzip2 `6a8690fc`, xz `a522a226`, lz4 `ebb370ca`, zstd `f8745da6`, mbedtls `2fc8413b` | in the AAR: arm64 `92332de41e661c2a5ce05df65c8a0a6367a99a2cb201e3b3eec7039c9cbc669e`, v7a `d8168c8e2e82fd7795ba8e0631fd3ca6a7614dec36e9e168c77eac0e38628cb9` |
| `libconscrypt_jni.so` | Full, Lite | TLS for the in-app ADB client | `org.conscrypt:conscrypt-android:2.5.3` | Apache-2.0 (includes BoringSSL: OpenSSL AND ISC) | https://github.com/google/conscrypt, tag 2.5.3 | `551ae4e301c571760d1791e647db6ed1dcb10d34dcae7aa12b67f220f2ce98d1` |
| `libspake2.so` | Full, Lite | SPAKE2 pairing for wireless debugging | `com.github.MuntashirAkon.spake2-java:spake2-android:2.2.1` (JitPack), pulled in by `libadb-android:3.1.1` | LGPL-3.0 (the POM); inside: `spake2.c` and `ed25519.h` derived from BoringSSL (ISC, Google), `curve25519_32.h` from fiat-crypto (MIT), `sha512.c` (LGPL-2.1-or-later). No BoringSSL or OpenSSL library is linked: the only NEEDED libraries are libm, libdl and libc, and only JNI functions are exported. | https://github.com/MuntashirAkon/spake2-java, 2.2.1 (`7615ddd680b990e14513ebb66eac4cb0dbf82464`), submodule spake2-c `0d15933e5ba3e662cb01245a7ac0dc9fca3eac31`. **Mirrored in `native-src/`** as `spake2-java-2.2.1-7615ddd680b990e14513ebb66eac4cb0dbf82464.tar.gz` and `spake2-c-0d15933e5ba3e662cb01245a7ac0dc9fca3eac31.tar.gz`. | in the AAR: arm64 `2c243f1aef14dedb6b289bf913858d9b7244fb783e5886c3b8ef286a20677d78`, v7a `55eaa46950873eb5f25690afb584e9e5a518ee5aa8f551e98cbba8f216fef34e` |
| `libimage_processing_util_jni.so`, `libsurface_util_jni.so` | Full, Lite | CameraX | `androidx.camera:camera-core:1.5.2` | Apache-2.0 | https://android.googlesource.com/platform/frameworks/support | `803d1a61481149431740ad1ff354c36066dff2a05500f0b179c61d77ad88ae16` |
| `libdatastore_shared_counter.so` | Full, Lite | AndroidX DataStore | `androidx.datastore:datastore-core-android:1.1.7` | Apache-2.0 | https://android.googlesource.com/platform/frameworks/support | `adca1d7cde73406fcca2a0eeabac63459adc9d1fe201b79ba08711fa2e331984` |
| `libdartjni.so` | Full, Lite | Dart `package:jni` bridge | pub.dev `jni` 1.0.3 | BSD-3-Clause | https://github.com/dart-lang/native | pub archive `f038e58b4dc2c9037f50e233175086337e0b305e356d28211bf55f21c504cbd3` |
| `libflutter.so` | Full, Lite | Flutter engine | `io.flutter:arm64_v8a_release` / `armeabi_v7a_release`, engine `5a2a6a42cce67f965cf540fcecf616faca624aa1` | BSD-3-Clause (plus the engine's own third-party licences, shown in the app's licence page) | https://github.com/flutter/flutter at that engine revision | arm64 jar `b79ddedc55cca44da1de7c2f581206c1ca6e7c7be08266e05a584c8f888efddb`. armeabi-v7a: the same engine revision (Flutter 3.44.9, `bin/internal/engine.version`); `armeabi_v7a_release-1.0.0-5a2a6a42cce67f965cf540fcecf616faca624aa1.jar` from download.flutter.io is `10a72c6f15835e6a795eb1d8b27ea7e6375d3cefceeeadbe45f266ee7ac56708` (40,779,042 bytes), and its `libflutter.so` is `a36f37b80900323ac95cfa8befbf6cd7569ca6c2b7f39fda8898b01c6c16b040`, the same file as in the SDK's `android-arm-release/flutter.jar`. `android/gradle/verification-metadata.xml` pins that jar's SHA-256. |

Not in a release APK:
- `libVkLayer_khronos_validation.so` and `libvmservice_snapshot.so` come with Flutter's debug or profile engine only.
- An older 32-bit test build carried the Google OCR pipeline. The release uses PaddleOCR on ONNX Runtime; the old Google OCR pipeline is absent from the exact signed Lite APK entry and DEX inventory.

OCR has no native library of its own. PaddleOCR PP-OCRv5 runs as ONNX models on the ONNX Runtime listed above.

## 2a. Libraries compiled into the two FFmpeg builds

### FFmpegKit 2.3.0 (full-gpl), FFmpeg n8.1.3

External libraries enabled in the configure line of the shipped `libavcodec.so`/`libavutil.so` (`--enable-gpl --enable-version3`): fontconfig, freetype, fribidi, gmp, gnutls, libmp3lame, libass, iconv, libtheora, libvorbis, libvpx, libwebp, libxml2, libopencore-amrnb, libshine, libspeex, libdav1d, libkvazaar, libx264, libxvid, libx265, libvidstab, librubberband, libilbc, libopus, libsnappy, libsoxr, libaom, chromaprint, libtwolame, libtesseract, libopenh264, libvo-amrwbenc, libzimg, libsrt, libharfbuzz, zlib (the system `libz.so`), mediacodec and jni. The table also lists the libraries those pull in. Versions, sources and licences are from the upstream licence notice published with the 2.3.0 binaries (`ffmpeg-kit-full-gpl-2.3.0-NOTICE.txt`); each library is built by `scripts/android/<library>.sh` in the ffmpeg-kit source, and the notice names the files each build changes.

| Library | Licence (SPDX) | Upstream source (pinned) | Compiled into | Mirrored in `native-src/` as |
|---|---|---|---|---|
| Chromaprint 1.6.2 | MIT AND LGPL-2.1-or-later | https://github.com/arthenica/chromaprint, tag v1.6.2 (commit 3b38c100022b) | libavformat | `ffmpeg-kit-dep_chromaprint-v1.6.2-3b38c100022b.tar.gz` |
| cpu_features 0.11.0 | Apache-2.0 | https://github.com/arthenica/cpu_features, tag v0.11.0 (commit 81d13c49649f) | libavcodec, libffmpegkit_abidetect | `ffmpeg-kit-dep_cpu_features-v0.11.0-81d13c49649f.tar.gz` |
| dav1d 1.5.5 | BSD-2-Clause | https://code.videolan.org/videolan/dav1d.git, tag 1.5.5 (commit 6c7bee685677) | libavcodec | `ffmpeg-kit-dep_dav1d-1.5.5-6c7bee685677.tar.gz` |
| Expat 2.10.0 | MIT | https://github.com/arthenica/libexpat, tag R_2_10_0 (commit a70841d9ffa6) | libavfilter | `ffmpeg-kit-dep_expat-R_2_10_0-a70841d9ffa6.tar.gz` |
| Fontconfig 2.18.4 | HPND-sell-variant | https://gitlab.freedesktop.org/api/v4/projects/890/packages/generic/fontconfig/2.18.4/fontconfig-2.18.4.tar.xz (sha256 95013637eff5f81d4871dd16cd098c273264c16d0f9f0b27cc43b81b2794bee3) | libavfilter | `ffmpeg-kit-dep_fontconfig-2.18.4.tar.xz` |
| FreeType 2.14.3 | FTL OR GPL-2.0-or-later | https://github.com/arthenica/freetype2, tag VER-2-14-3 (commit 0a0221a1347e) | libavfilter | `ffmpeg-kit-dep_freetype-VER-2-14-3-0a0221a1347e.tar.gz` |
| GNU FriBidi 1.0.18 | LGPL-2.1-or-later | https://github.com/arthenica/fribidi, tag v1.0.18 (commit 15393e4937aa) | libavfilter | `ffmpeg-kit-dep_fribidi-v1.0.18-15393e4937aa.tar.gz` |
| GIFLIB 5.2.2 | MIT | https://github.com/arthenica/giflib, tag 5.2.2 (commit 44241952659c) | libavfilter | `ffmpeg-kit-dep_giflib-5.2.2-44241952659c.tar.gz` |
| GNU MP 6.3.0 | LGPL-3.0-or-later OR GPL-2.0-or-later | https://github.com/arthenica/gmp, tag v6.3.0 (commit 1ef03152c004) | libavformat | `ffmpeg-kit-dep_gmp-v6.3.0-1ef03152c004.tar.gz` |
| GnuTLS 3.8.13 | LGPL-2.1-or-later | https://www.gnupg.org/ftp/gcrypt/gnutls/v3.8/gnutls-3.8.13.tar.xz (sha256 ffed8ec1bf09c2426d4f14aae377de4753b53e537d685e604e99a8b16ca9c97e) | libavformat | `ffmpeg-kit-dep_gnutls-3.8.13.tar.xz` |
| HarfBuzz 14.6.0 | MIT-Modern-Variant AND MIT | https://github.com/arthenica/harfbuzz, tag 14.6.0 (commit c7a7457b7385) | libavfilter | `ffmpeg-kit-dep_harfbuzz-14.6.0-c7a7457b7385.tar.gz` |
| libjpeg-turbo 3.2.1 | IJG AND BSD-3-Clause AND Zlib | https://github.com/arthenica/libjpeg-turbo, tag 3.2.1 (commit 7b4993786d85) | libavfilter | `ffmpeg-kit-dep_libjpeg-turbo-3.2.1-7b4993786d85.tar.gz` |
| Kvazaar 2.3.2 | BSD-3-Clause | https://github.com/arthenica/kvazaar, tag v2.3.2 (commit 6040962bed5c) | libavcodec | `ffmpeg-kit-dep_kvazaar-v2.3.2-6040962bed5c.tar.gz` |
| LAME 3.100 | LGPL-2.0-or-later | https://github.com/arthenica/lame, tag RELEASE__3_100 (commit b8f6b9e0fdbf) | libavcodec | `ffmpeg-kit-dep_lame-RELEASE__3_100-b8f6b9e0fdbf.tar.gz` |
| Leptonica 1.87.0 | BSD-2-Clause | https://github.com/arthenica/leptonica, tag 1.87.0 (commit 13275a278eb5) | libavfilter | `ffmpeg-kit-dep_leptonica-1.87.0-13275a278eb5.tar.gz` |
| libaom 3.15.3 | BSD-2-Clause | https://github.com/arthenica/libaom, tag v3.15.3 (commit b141d9c45db2) | libavcodec | `ffmpeg-kit-dep_libaom-v3.15.3-b141d9c45db2.tar.gz` |
| libass 0.17.5 | ISC | https://github.com/arthenica/libass, tag 0.17.5 (commit 4a05d8127f52) | libavfilter | `ffmpeg-kit-dep_libass-0.17.5-4a05d8127f52.tar.gz` |
| GNU libiconv 1.19.1 | LGPL-2.1-or-later | https://ftp.gnu.org/gnu/libiconv/libiconv-1.19.1.tar.gz (sha256 9a06844846d664d7122161700c10a64480d7c7bcead3091925a785b38c91edab) | libavcodec, libavformat | `ffmpeg-kit-dep_libiconv-1.19.1.tar.gz` |
| libilbc 3.0.4 | BSD-3-Clause | https://github.com/arthenica/libilbc, tag v3.0.4 (commit cd064edf2c6c) | libavcodec | `ffmpeg-kit-dep_libilbc-v3.0.4-cd064edf2c6c.tar.gz`, `ffmpeg-kit-dep_abseil-cpp-for-libilbc-1bae23e32ba1.tar.gz` (its abseil-cpp submodule, commit `1bae23e32ba1f1af7c7d1488a69a351ec96dc98d`) |
| libogg 1.3.6 | BSD-3-Clause | https://github.com/arthenica/ogg, tag v1.3.6 (commit be05b13e98b0) | libavcodec | `ffmpeg-kit-dep_libogg-v1.3.6-be05b13e98b0.tar.gz` |
| libpng 1.6.59 | libpng-2.0 | https://github.com/arthenica/libpng, tag v1.6.59 (commit cd952f49f95b) | libavfilter | `ffmpeg-kit-dep_libpng-v1.6.59-cd952f49f95b.tar.gz` |
| libsamplerate 0.2.2 | BSD-2-Clause | https://github.com/arthenica/libsamplerate, tag 0.2.2 (commit c96f5e3de9c4) | libavfilter | `ffmpeg-kit-dep_libsamplerate-0.2.2-c96f5e3de9c4.tar.gz` |
| libtheora 1.2.0 | BSD-3-Clause | https://github.com/arthenica/theora, tag v1.2.0 (commit 8e4808736e9c) | libavcodec | `ffmpeg-kit-dep_libtheora-v1.2.0-8e4808736e9c.tar.gz` |
| vid.stab 1.1.2 | GPL-2.0-or-later | https://github.com/arthenica/vid.stab, tag v1.1.2 (commit 92bc0b0f369f) | libavfilter | `ffmpeg-kit-dep_vid.stab-v1.1.2-92bc0b0f369f.tar.gz` |
| libvorbis 1.3.7 | BSD-3-Clause | https://github.com/arthenica/vorbis, tag v1.3.7 (commit 0657aee69dec) | libavcodec | `ffmpeg-kit-dep_libvorbis-v1.3.7-0657aee69dec.tar.gz` |
| libvpx 1.17.0 | BSD-3-Clause | https://github.com/arthenica/libvpx, tag v1.17.0 (commit 6df3ec345578) | libavcodec | `ffmpeg-kit-dep_libvpx-v1.17.0-6df3ec345578.tar.gz` |
| libwebp 1.6.0 | BSD-3-Clause | https://github.com/arthenica/libwebp, tag v1.6.0 (commit 4fa219123383) | libavcodec, libavfilter | `ffmpeg-kit-dep_libwebp-v1.6.0-4fa219123383.tar.gz` |
| libxml2 2.15.4 | MIT | https://github.com/arthenica/libxml2, tag v2.15.4 (commit 96498992efa4) | libavformat | `ffmpeg-kit-dep_libxml2-v2.15.4-96498992efa4.tar.gz` |
| GNU Nettle 3.10.2 | LGPL-3.0-or-later OR GPL-2.0-or-later | https://ftp.gnu.org/gnu/nettle/nettle-3.10.2.tar.gz (sha256 fe9ff51cb1f2abb5e65a6b8c10a92da0ab5ab6eaf26e7fc2b675c45f1fb519b5) | libavformat | `ffmpeg-kit-dep_nettle-3.10.2.tar.gz` |
| OpenCORE-AMR 0.1.6 | Apache-2.0 | https://github.com/arthenica/opencore-amr, tag v0.1.6 (commit 7dba8c322384) | libavcodec | `ffmpeg-kit-dep_opencore-amr-v0.1.6-7dba8c322384.tar.gz` |
| OpenH264 2.6.0 | BSD-2-Clause | https://github.com/arthenica/openh264, tag v2.6.0 (commit 652bdb7719f3) | libavcodec | `ffmpeg-kit-dep_openh264-v2.6.0-652bdb7719f3.tar.gz` |
| OpenSSL 3.5.9 | Apache-2.0 | https://github.com/arthenica/openssl, tag openssl-3.5.9 (commit 45e844fa2a14) | libavformat | `ffmpeg-kit-dep_openssl-openssl-3.5.9-45e844fa2a14.tar.gz` |
| Opus 1.6.1 | BSD-3-Clause | https://github.com/arthenica/opus, tag v1.6.1 (commit 22244de5a79b) | libavcodec | `ffmpeg-kit-dep_opus-v1.6.1-22244de5a79b.tar.gz` |
| Rubber Band Library 4.0.0 | GPL-2.0-or-later | https://github.com/arthenica/rubberband, tag v4.0.0 (commit 1d95888bec3a) | libavfilter | `ffmpeg-kit-dep_rubberband-v4.0.0-1d95888bec3a.tar.gz` |
| shine 3.1.1 | LGPL-2.0-only | https://github.com/arthenica/shine, tag 3.1.1 (commit 97f188efc3dc) | libavcodec | `ffmpeg-kit-dep_shine-3.1.1-97f188efc3dc.tar.gz` |
| Snappy 1.2.2 | BSD-3-Clause | https://github.com/arthenica/snappy, tag 1.2.2 (commit 6af9287fbdb9) | libavcodec | `ffmpeg-kit-dep_snappy-1.2.2-6af9287fbdb9.tar.gz` |
| SoX Resampler (libsoxr) 0.1.3 | LGPL-2.1-or-later | https://github.com/arthenica/soxr, tag 0.1.3 (commit 945b592b7047) | libswresample | `ffmpeg-kit-dep_soxr-0.1.3-945b592b7047.tar.gz` |
| Speex 1.2.1 | BSD-3-Clause | https://github.com/arthenica/speex, tag Speex-1.2.1 (commit 5dceaaf3e23e) | libavcodec | `ffmpeg-kit-dep_speex-Speex-1.2.1-5dceaaf3e23e.tar.gz` |
| SRT 1.5.7 | MPL-2.0 | https://github.com/arthenica/srt, tag v1.5.7 (commit 899348d8318e) | libavformat | `ffmpeg-kit-dep_srt-v1.5.7-899348d8318e.tar.gz` |
| Tesseract 5.5.4 | Apache-2.0 | https://github.com/arthenica/tesseract, tag 5.5.4 (commit 7e548e6eff17) | libavfilter | `ffmpeg-kit-dep_tesseract-5.5.4-7e548e6eff17.tar.gz` |
| LibTIFF 4.7.2 | libtiff | https://github.com/arthenica/libtiff, tag v4.7.2 (commit d01a94be176f) | libavfilter | `ffmpeg-kit-dep_libtiff-v4.7.2-d01a94be176f.tar.gz` |
| TwoLAME 0.4.0 | LGPL-2.1-or-later | https://github.com/arthenica/twolame, tag 0.4.0 (commit bec406999647) | libavcodec | `ffmpeg-kit-dep_twolame-0.4.0-bec406999647.tar.gz` |
| VisualOn AMR-WB encoder 0.1.3 | Apache-2.0 | https://github.com/arthenica/vo-amrwbenc, tag v0.1.3 (commit 080af7540562) | libavcodec | `ffmpeg-kit-dep_vo-amrwbenc-v0.1.3-080af7540562.tar.gz` |
| x264 core 165, commit b35605ace3dd | GPL-2.0-or-later | https://github.com/arthenica/x264, commit b35605ace3dd | libavcodec | `ffmpeg-kit-dep_x264-b35605ace3dd.tar.gz` |
| x265 4.2 | GPL-2.0-or-later | https://github.com/arthenica/x265, tag 4.2 (commit e444744c0397) | libavcodec | `ffmpeg-kit-dep_x265-4.2-e444744c0397.tar.gz` |
| Xvid 1.3.7 | GPL-2.0-or-later | https://github.com/arthenica/xvidcore, tag release-1_3_7 (commit d7eeb1a838fb) | libavcodec | `ffmpeg-kit-dep_xvidcore-release-1_3_7-d7eeb1a838fb.tar.gz` |
| zimg 3.0.6 | WTFPL | https://github.com/arthenica/zimg, tag release-3.0.6 (commit f819b14e8f39) | libavfilter | `ffmpeg-kit-dep_zimg-release-3.0.6-f819b14e8f39.tar.gz` |
| LLVM libc++ (libc++_shared.so, from Android NDK r29, 29.0.14206865) | Apache-2.0 WITH LLVM-exception | Android NDK r29 | shipped as `libc++_shared.so` | not mirrored (part of the NDK) |

The four tarballs from release servers (Fontconfig, GnuTLS, libiconv, Nettle) match the SHA-256 the notice gives. GitHub and GitLab archives are of the full commit hashes; the notice gives 12-character prefixes.

### libmpv (libmpv-android-video-build v1.1.7, `default` flavour), FFmpeg n6.0

FFmpeg is configured with `--disable-gpl --disable-nonfree --enable-version3 --enable-mbedtls --enable-libdav1d --enable-libxml2` and only the decoders, demuxers, parsers and protocols listed in `buildscripts/flavors/default.sh`; libass, FreeType, FriBidi and HarfBuzz are linked through mpv. Versions are from `buildscripts/include/depinfo.sh`, fetched by `include/download-deps.sh` as shallow clones of these tags.

| Library | Licence (SPDX) | Upstream source (pinned) | Mirrored in `native-src/` as |
|---|---|---|---|
| mpv | LGPL-2.1-or-later (built with `-Dgpl=false`) | https://github.com/mpv-player/mpv, commit `78d43740f52db817d98bcf24fb30a76ab6fa13ff`, plus `buildscripts/patches/mpv/mpv_lavc_set_java_vm.patch` | `mpv-78d43740f52db817d98bcf24fb30a76ab6fa13ff.tar.gz` |
| FFmpeg 6.0 | LGPL-3.0-or-later (as configured) | https://github.com/FFmpeg/FFmpeg, tag `n6.0` (commit `ea3d24bbe3c58b171e55fe2151fc7ffaca3ab3d2`), plus `buildscripts/patches/ffmpeg/*.patch` | `ffmpeg-6.0.tar.xz` |
| mbedtls 3.4.0 | Apache-2.0 OR GPL-2.0-or-later | https://github.com/Mbed-TLS/mbedtls, tag `v3.4.0` (commit `1873d3bfc2da771672bd8e7e8f41f57e0af77f33`) | `libmpv-dep_mbedtls-v3.4.0-1873d3bfc2da.tar.gz` |
| dav1d 1.2.0 | BSD-2-Clause | https://code.videolan.org/videolan/dav1d, tag `1.2.0` (commit `676a864a11af2c0522e1f992e770589543894686`) | `libmpv-dep_dav1d-1.2.0-676a864a11af.tar.gz` |
| libxml2 2.10.3 | MIT | https://gitlab.gnome.org/GNOME/libxml2, tag `v2.10.3` (commit `f507d167f1755b7eaea09fb1a44d29aab828b6d1`) | `libmpv-dep_libxml2-v2.10.3-f507d167f175.tar.gz` |
| FreeType 2.13.0 | FTL OR GPL-2.0-or-later | https://gitlab.freedesktop.org/freetype/freetype, tag `VER-2-13-0` (commit `de8b92dd7ec634e9e2b25ef534c54a3537555c11`) | `libmpv-dep_freetype-VER-2-13-0-de8b92dd7ec6.tar.gz` |
| FriBidi 1.0.12 | LGPL-2.1-or-later | https://github.com/fribidi/fribidi, tag `v1.0.12` (commit `6428d8469e536bcbb6e12c7b79ba6659371c435a`) | `libmpv-dep_fribidi-v1.0.12-6428d8469e53.tar.gz` |
| HarfBuzz 7.2.0 | MIT | https://github.com/harfbuzz/harfbuzz, tag `7.2.0` (commit `a321c4fee56b15247c10f9aa3db7e7ccb3b8173b`) | `libmpv-dep_harfbuzz-7.2.0-a321c4fee56b.tar.gz` |
| libass 0.17.1 | ISC | https://github.com/libass/libass, tag `0.17.1` (commit `e8ad72accd3a84268275a9385beb701c9284e5b3`) | `libmpv-dep_libass-0.17.1-e8ad72accd3a.tar.gz` |
| media-kit-android-helper | MIT | https://github.com/media-kit/media-kit-android-helper, commit `42054e5d479f39ccbb0ae604862e2bcaf59b74c2` (`libmediakitandroidhelper.so`) | `media-kit-android-helper-42054e5d479f39ccbb0ae604862e2bcaf59b74c2.tar.gz` |

The build scripts, patches and flavour files are in `libmpv-android-video-build-v1.1.7-fe8c3ac1a91c09aa6fb1deccbc833f1bafa54768.tar.gz`. The Android NDK used was 25.2.9519653.

## 2b. Third-party code inside the Office engine (Full and Lite)

`assets/license.html` in the Office bundle, shipped with the engine, names the third-party code compiled into Collabora Office 26.04.6.0: Argon2, Boost, Cairo, CoinMP, Dragonbox, fast_float, expat, FreeType, fontconfig, frozen, GLM, Graphite2, HarfBuzz, Hunspell, Hyphen, ICU, libabw, libcdr, libcmis, libcurl, libe-book, libepubgen, libetonyek, libexttextcat, libfixmath, libfreehand, libjpeg-turbo, liblangtag, libtiff, liborcus, libmspub, libmwaw, libnumbertext, libodfgen, libpng, libwebp, libpagemaker, libqxp, librevenge, libstaroffice, libvisio, libwpd, libwpg, libwps, libxml2, libxslt/libexslt, libzmf, Lightproof, lcms2, md4c, mdds, MyThes, NSS, OpenSSL, Pixman, Random123, Raptor, Rasqal, Redland, SANE, the SVGPathSeg polyfill, xmlsec, Zstandard and zxcvbn-c; fonts (OpenSymbol, Caladea, Carlito, DejaVu, Liberation, Noto and others) and the Colibre icons (CC BY-SA 4.0). Each licence text is in that file, which the app shows. The source pin and per-dependency receipts follow the source-built Collabora commit; the separate Office source materials include the licence notices and 116 external inputs, 111 with consumption proven and five included as fetch-only (consumption not proven). The upstream notice names additional components; features disabled at build time are not claimed as compiled.

## 3. Java, Kotlin and Dart dependencies

- **Maven (Gradle):** every artifact, with its SHA-256, is in `android/gradle/verification-metadata.xml`. The licence of each Gradle library is in `legal/NATIVE-AND-MODEL-LICENSES.md` and `assets/haley/license_native.txt`. These are exact upstream releases, and their sources are at the projects named there.
- **Dart (pub.dev):** every package, version and SHA-256 is in `pubspec.lock`. The licences are in `legal/DART-PACKAGE-LICENSES.md`.

## 4. Models are data

Model files are data the app loads. They are not part of Haley's program, and each model, voice and dictionary is a separate work under its own licence, listed with its source in `legal/NATIVE-AND-MODEL-LICENSES.md` and `assets/haley/license_models.txt`. The downloadable ones (chat and vision models, ACE-Step, Opus-MT language packs and others) stay outside the APK. These are bundled in the release APKs, staged as BUILDING.md describes:

| Model | APK | Licence | Source | Pinned in the build |
|---|---|---|---|---|
| M2M100 418M offline translator, packaged in the APK as `translate/m2m100-418m/encoder_model_quantized.onnx.pack`, `decoder_model_merged_quantized.onnx.pack`, `sentencepiece.bpe.model` and `tokenizer.json` (`-PhaleyTranslation=true`). The build takes in `encoder_model_quantized.onnx` and `decoder_model_merged_quantized.onnx`, checks them, and stages them byte for byte as `.onnx.pack`, so each pin below is also the hash of the packaged file. | Full | MIT | https://huggingface.co/facebook/m2m100_418M, through Xenova's ONNX conversion (https://huggingface.co/Xenova/m2m100_418M) | encoder 287,856,370 bytes `13a94e354a9140764eb81102d77d3ec6952d796e6f113c651eeb3c3443da0386`; decoder 344,128,178 bytes `007654bcabb6cea6fd3bde34ce933137b431330b3755781145d7b6906270b45a`; sentencepiece 2,423,393 bytes `d8f7c76ed2a5e0822be39f0a4f95a55eb19c78f4593ce609e2edbc2aea4d380a`; tokenizer 7,988,527 bytes `03d9e111731c2d71f39a2c2a88499743e4c251385d07f0384b4349a23ba54363` (`android/app/build.gradle.kts`) |
| Speech recognition (Zipformer transducer) and Silero VAD | Full, Lite | Apache-2.0; Silero VAD MIT | https://github.com/k2-fsa/sherpa-onnx; https://github.com/snakers4/silero-vad | hashes in BUILDING.md (voice bundle) |
| Wake spotter (Zipformer keyword spotter) | Full, Lite | Apache-2.0 | https://github.com/k2-fsa/sherpa-onnx | hashes in BUILDING.md (wake bundle) |
| Sound tags (Zipformer small audio tagging) | Full, Lite | Apache-2.0; labels AudioSet CC BY 4.0 | https://huggingface.co/k2-fsa/sherpa-onnx-zipformer-small-audio-tagging-2024-04-15 | SHA-256 in `android/app/build.gradle.kts` |
| PaddleOCR PP-OCRv5 mobile (detector and three recognizers) | Full, Lite | Apache-2.0 | https://huggingface.co/PaddlePaddle | SHA-256 in `android/app/build.gradle.kts` and `tool/ocr/stage_ppocrv5.py` |
| SDXS-512-0.9 (q4_0 GGUF) | Full | CreativeML OpenRAIL++-M | https://huggingface.co/IDKiro/sdxs-512-0.9 | size in `android/app/build.gradle.kts` |
| Stable Audio Open Small (DiT, Oobleck) and T5 base encoder (Q4_K_M GGUF) | Full | Stability AI Community License; T5 Apache-2.0 | see `assets/haley/license_stable_audio.txt` | sizes in `android/app/build.gradle.kts` |

## 4a. Licence texts shipped in the app

`assets/haley/license_texts.txt` holds the verbatim licence texts and notices for the bundled libraries: ONNX Runtime (MIT); iroh (MIT, also Apache-2.0); Shizuku-API (MIT); PDFium (BSD-3-Clause, parts Apache-2.0); libarchive (BSD-2-Clause); JGit (Eclipse Distribution License 1.0); the Conscrypt NOTICE; the ZXing NOTICE; and the full Apache License 2.0, which covers sherpa-onnx, Kokoro, PaddleOCR, all-MiniLM-L6-v2, ZXing, Conscrypt, AppAuth, AndroidX, the libarchive Android wrapper, libadb-android, the Apache-2.0 parts of PDFium, and iroh's alternative licence. NOTICE.md points to the same set. The model licences, with the MIT text for Silero VAD and M2M100 418M, are in `assets/haley/license_models.txt`.

## 5. Unresolved

These could not be established from the binaries, the bundles, the caches or the upstream repositories. They are open, and are not claimed to be harmless.

1. **Office external inputs.** The separate corresponding source materials retain exact build/source receipts and notices: 116 external inputs, 111 with consumption proven and five fetch-only labelled uncertain. PDFium publisher binaries are accompanied by source pointers/notices, not falsely represented as all dependency source mirrored.
2. **The final link command for the armeabi-v7a `libhaley_apm.so`** was not recorded. The flags are reconstructed from the Meson build files and the binary, and the kept build output matches the tracked file byte for byte, but the exact command line is not on record.

The armeabi_v7a_release Flutter jar is pinned in android/gradle/verification-metadata.xml; assets/haley/license_texts.txt names the libarchive Android wrapper repository.
