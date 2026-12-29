# Windows preview acceptance

This is for the unsigned development preview from 4d9fe6d, with its exact
bundle receipt. It is not an installer. Keep all adjacent DLLs and data in
place. Use a disposable interactive Windows account or test VM for native
tests: the picker writes a per-user preference under Software/Haley/WindowsPreview,
so do not run setup acceptance against the owner's profile. Start with the
network disconnected in the test environment, not on the host. Use existing
verified external GGUF weights and a small disposable invalid GGUF file. Never
include a local account path or model contents in the report.

| Case | Steps | Pass evidence |
| --- | --- | --- |
| Normal launch | Start Haley.exe without switches. Tab to Choose local model and press Enter. | Native dialog opens and is owned by Haley. No model helper or provider request before selection. |
| Cancel first setup | Press Escape once in the dialog, then Tab. | No selected model or stored preference, and setup remains reachable by keyboard. |
| Select and persist | Choose the pinned local GGUF from a synthetic folder with spaces. Ask a simple arithmetic question, close, reopen, and Ask again. | Text answer both times offline; reopening verifies the saved file and does not write it back. |
| Failed replacement | From a working model, choose the invalid GGUF, then separately dismiss the picker. Ask again after each. | Prior model still answers; saved preference unchanged. |
| Saved file missing | Close Haley, rename only the fixture file, then reopen. Dismiss picker once and restore fixture. | Recovery message remains on cancel; no silent model switch or online fallback. |
| Native keyboard and Narrator | Verify Tab, Shift+Tab, Enter and Escape through picker and chat. With Narrator in the test account, repeat with large text. | Focus returns to a useful Haley control, chooser and request status are announced, all controls usable without mouse. |
| Cancel after dispatch | Use a synthetic prompt and cancel after helper input. Try Ask and Change while it is settling; retry afterward. | No new helper until old helper exits, no late answer published, fresh Ask works. If settling was too quick to observe, mark that portion inconclusive. |

Record exact app revision/digest, receipt verification, OS version, controls
used, and each case as pass, fail, or not run. Widget, silent speech and helper
tests are not proof of native picker, Narrator, live microphone or audible
output. Do not report an installer, voice-feature parity or live sync from
this preview.
## Separate voice preview: before the build

On the already staged voice source, check the generated Flutter plugin manifest
with the Windows-only preflight before compiling. This expects exactly
`record_windows`. A future broader build needs its own reviewed inventory.

```powershell
dart run tool/check_windows_voice_preview_plugins.dart <staged-plugin-manifest>
```

This is an inventory check only. Keep the lockfile, runtime hashes, a no-network
build environment, and the post-build bundle receipt checks. Do not replace the
small Windows package manifest with the full shared manifest: the pinned shared
media plugin scripts can attempt to download additional native libraries during
CMake setup, even when those features never open at runtime.
