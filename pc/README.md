# Haley on Windows

This is the Windows target for Haley, not a second assistant. Android stays at the repository root; this target is isolated under pc/. Both targets will use agreed portable contracts when the shared core is reviewed.

## Current status

The Windows development preview runs typed offline chat with the pinned
llama.cpp helper over a private pipe and an independently verified external
GGUF. It does not bundle weights, save preview text, or fall back online.
No network listener, phone integration, or live sync is enabled.

- **Built development preview:** the unsigned x64 build from b34b440
  (Haley.exe SHA-256 798F2B16B270BBBB058B868E1211BB8F16B409DA9FB2A86070AE41D97522998B)
  was built on D:. On normal launch it offers Choose local model, without
  an extra command-line argument. A hidden native window started and closed
  normally, and no model process started without a request. The installed
  app, real picker and native screen reader remain untested.
- **Source after that build:** Ask and model switching wait for a cancelled
  helper to exit. The candidate verifies and loads the exact same open model
  file; it rejects missing, invalid and nonlocal file attributes. The unsigned
  preview predates these changes. On the Windows host, 39 standard tests plus
  separate opt-in checks passed. The chat widget used the older verified
  preview helper with actual external weights for Ask, Cancel before dispatch
  and a fresh Ask. A separate private-pipe run exercised the exact-handle
  candidate; it was not packaged or tested through a normal app launch.
- **Offline speech candidate:** the setup-screen Read Aloud test used real Amy
  synthesis and silent Windows rendering. Stop aborted an active reply and
  a fresh reply completed on retry. Stop also interrupts checking voice files
  at the next read boundary, before any worker can start. A scratch test using
  the unchanged Android spoken-text formatter passed the same silent flow.
  Normal launch does not activate Read Aloud. Shared formatter wiring,
  production runtime and external voice verification, and audible native
  playback are still open. Speech recognition and wake word are not enabled.
- **Sync evidence:** both exact candidate libraries retained forgotten
  synthetic data in native checkpoints and exports. Neither is selected.
  The separate recovery fixture protects UI, model and outbound readers
  from incomplete or mismatched deletion ledgers, assuming trusted current
  evidence. This is not a live sync implementation. See [the sync design](SYNC-DESIGN.md).

This is not an installer. No package was installed, signed or distributed.

## Exact Windows preview for the next native check

The later 4d9fe6d unsigned x64 text-only preview supersedes the historical
b34b440 package above. Its 13-file receipt matched and normal hidden startup
and exit passed. The real native picker, Narrator, microphone, installer and
live sync were not tested. Follow [Windows preview acceptance](WINDOWS-PREVIEW-ACCEPTANCE.md)
in a disposable test profile; do not use the owner's Windows profile for the
setup/persistence cases.

## Build lane

- Work only under pc/ from the isolated Windows worktree. Never import the root Android lib/ or change the Android app to build this target.
- Use the existing pinned Flutter SDK and the supported Visual Studio Desktop development with C++ toolchain.
- After bus review and build-slot coordination, build the Windows release from this directory. Keep generated output in the Windows-specific D: scratch lane, separate from Android. No Gradle build is needed for Windows.
- For a reviewed setup-enabled development preview, retain both compile-time flags: `HALEY_WINDOWS_MODEL_SETUP=true` and `HALEY_WINDOWS_LOCAL_PREVIEW=true`. Record the source revision, flags, helper digest, and complete bundle receipt before any native test. A normal launch should not require developer arguments.
- The bundled Windows runner and its dependencies are inputs to a separate Haley Windows installer executable. Do not treat a standalone runner copied out of that bundle as the installer.
- Models stay outside both installers. Installer packaging, signing, upgrade and removal validation are later work; no public publishing is implied.

See SYNC-DESIGN.md for the review draft. No shared-core or cross-device implementation starts before review.

#### Native Ask/Cancel acceptance (not run)

In an isolated interactive profile, build the exact reviewed revision before
testing: the existing binary predates both waiting fixes. Start a synthetic
request, cancel after the helper has received input, and try Ask and Change
before it exits. Neither should be actionable. Once the old helper exits,
retry and confirm a fresh answer with no text from the cancelled request.
A fast exit that makes the waiting interval unobservable is inconclusive for
that interval, not a failure. Record revision, helper PID transitions, and
visible status only. Do not count the model-backed host widget run as a native
window pass: it cancelled before stdin dispatch. The earlier private-pipe
post-dispatch cancellation check did not exercise the Windows UI.
