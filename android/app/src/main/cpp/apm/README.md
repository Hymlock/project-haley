libhaley_apm.so (arm64, in jniLibs) = haley_apm.cc linked statically with webrtc-audio-processing 1.3
(freedesktop PulseAudio release, BSD-3-Clause, COPYING-webrtc-audio-processing here) and abseil-cpp
20230125.1 (Apache-2.0, pinned by the release's Meson wrap hash). Source tarball md5
165b07e52ffdfe8c5b92a90f2ccc8691, sha256 4849f87157215a6b27c48adb1e7f6820048daf4df32a0ca87bc84d111a288e7c.
Rebuild: Project Haley/Build-ApmNative.ps1 (Meson 1.6.1 + NDK 28.2, static, release).
Check: tool/apm_check.cc on an arm64 device or emulator (Dec 11, x86_64 emulator with arm64
translation): echo reduced 29 to 55 dB across 16/24/48 kHz speech, 40 to 250 ms delays and noise;
the owner's voice over hers kept within 4 dB.
