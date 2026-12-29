# D2 synthetic fixture manifest

This is executable fixture validation only, not an implementation or a sync proof. No CRDT dependency, phone, LAN listener, credential, real history, encrypted store or merge is exercised here. The Flutter test checks that the comparison input names both arrival orders, recovery and capacity cases and distinguishes synthetic record IDs even when content or timestamps match.

The Windows test runs inside pc/ using the existing development project. Keep live Android/Windows layout decisions out of this fixture. After direct D2 approval, run the same cases against both candidate engines with disposable stores, then compare traces. The authoritative scenarios and separate owner gates remain in the PC master plan, sections 23, 30 and 30.1.
## Candidate preflight (public release documentation; not installed)

- [crdt 5.1.3](https://pub.dev/packages/crdt) (Apache-2.0 [license](https://pub.dev/packages/crdt/license), published direct dependencies meta and uuid). Start with its ephemeral MapCrdt and changesets as a merge comparator, not the app storage layer or network sync.
- [crdt_lf 5.5.0](https://pub.dev/packages/crdt_lf/versions) is the proposed exact fallback pin, not an upgrade policy. [Publisher metadata](https://pub.dev/packages/crdt_lf) lists MIT, crypto and hlc_dart, and describes add-wins/last-writer-wins maps plus snapshots. Its [release history](https://pub.dev/packages/crdt_lf/changelog) lists separate history and developer tooling; do not install or run any tools from the package. If approved, inspect exact archives, indirect package licenses and the resolved hashes before selecting a release dependency.

These libraries reconcile values, not the user's intent to forget. They must be tested behind the same existing plan boundary: exact ID and content-free deletion evidence authoritative before publication, pairing generation unchanged by old imports, and confirmed no readable forgotten body through any approved snapshot, history or restore path. An add-wins result, a newer stale edit, or an old import cannot override a deletion. Do not call a merge-counter success encryption, durable recovery, or physical erasure. Reject a candidate if its supported checkpoint path cannot honor those invariants without persistent stale plaintext.

Next evidence after the owner's approval: isolated synthetic-only comparative proof, side-by-side receipts for both delivery orders and interrupted recovery, and no phone/LAN/app runtime enablement. The fixture manifest remains unchanged until a deliberate version bump.

## Reproduce the synthetic recovery guard

Run the portable check with Python 3 and its standard SQLite module. Use a
disposable scratch directory rather than the checked-out source or a Haley
profile. Copy only these two fixture files into it:

- d2_atomic_guard.py
- d2_synthetic_manifest.json

From the scratch directory run: python d2_atomic_guard.py

The script creates disposable databases next to its copy and removes them on
success. It forces four process-exit points, checks both restored replicas,
and verifies that UI, model and outbound reads share the same deletion gate.
The capacity check confirms 5,100 fences and 260 live turns without testing
the speed of real-history replication. The exact-checkpoint check rejects an
unsolicited newer revision. A correctly numbered payload with missing,
substituted or duplicate deletion IDs cannot publish or acknowledge; the
complete reordered payload passes.

The harness supplies the trusted generation, revision and expected digest.
It does not authenticate those inputs, identify an independently current
recovery source, verify actual key disposal or open any real Haley data.
Neither candidate CRDT is run by this script. See the candidate-run recipe
for reproduction of the separate library comparison.

### Windows offline speech C API smoke

With the already-reviewed Windows x64 Sherpa 1.12.39 development files, compile
windows_speech_native_smoke.cpp as a C++17 console executable against
sherpa-onnx-c-api.lib. Stage its matching sherpa-onnx-c-api.dll and
onnxruntime.dll next to the executable only in the isolated QA directory.
Give the fixture one argument: the directory of the verified external Piper
Amy model, tokens.txt, and espeak-ng-data directory. First run it with an
absent directory and require exit 3, then use the verified directory and
require a success receipt. It generates only fixed synthetic phrases in
memory, does not open a speaker or microphone, and treats a partial return
after Stop as cancelled rather than playable. This is not installer guidance
or approval to ship the cached DLLs.

### Silent Windows playback Stop smoke

Compile windows_audio_stop_smoke.cpp with the Windows SDK as C++17 and link
ole32.lib. Use a Windows host with an active default playback endpoint. It
uses a shared WASAPI session, queues only silence, verifies that Stop + Reset
flushes pending frames, and checks a new queue drains. It does not speak,
capture, or change any device settings. Exit 3 or 4 is inconclusive, not a
pass; no default endpoint or no queued frames at Stop were observed.

### Windows Amy voice through the private process pipe

For QA only, compile pc/native/local_voice_helper.cpp as C++17 with
HALEY_VOICE_QA_SILENT, the cached Sherpa C API development files, and ole32.lib.
Name it haley-local-voice-qa.exe and stage the matching runtime DLLs next to
it in isolated scratch. Run test/fixtures/windows_voice_pipe_smoke.dart
with that executable and the verified external Amy voice directory. It
checks missing voice, exact child cancellation during real silent playback,
and success of a fresh request. No audible playback, normal-launch
registration, release dependency pinning or package validation is implied.


### Windows process-level reuse check for HaleyJobQueue

Use a disposable offline Flutter checkout of the shared Android source at
878a659 (queue source SHA-256
84DC68BEDBD5CF45344E39AB94795152ADBA847341CEE0FB7FC532239951D987).
Copy windows_queue_process_test.dart.txt to
test/dot_windows_queue_process_test.dart in that scratch checkout only.
Create a fresh empty synthetic directory on a local Windows drive and set
HALEY_QUEUE_FIXTURE_ROOT to its absolute path. Start two separate Flutter
test --no-pub invocations for that file, with HALEY_QUEUE_FIXTURE_ROLE set
to holder and peer respectively. The test checks distinct process IDs and
waits at most 40 seconds for each coordination marker. Both peers must exit
successfully. Do not run against an app's actual queue or reuse an old
fixture directory. No native shell, tray, app data, generators or network
required.


For the interrupted-owner case set HALEY_QUEUE_FIXTURE_EXIT=1 for both
invocations and use another empty directory. The synthetic holder writes
planned-exit and intentionally exits without completing or unlocking its
job. After its test launcher returns nonzero, verify that planned-exit
contains the same PID as held and that this fixture process has exited.
Then create the owner-exited marker in the same isolated directory. The
peer must pass; never count the interrupted holder as a conventional pass.
Expected persisted states: interrupted first job uncertain, abandoned
waiting owner job cancelled, peer's own job done, explicitly cancelled job
still cancelled. This checks OS process exit, not simulated power loss.

Windows wake model proof: windows_wake_model_contract.py is scratch-only. Pass the pinned trained model, the existing 16 kHz signed PCM synthetic nonwake clip, then 16 kHz mono PCM WAVs named positive.wav (Haley), near.wav (Bailey), and other.wav (ordinary speech). The reported run used existing Windows CPU onnxruntime 1.26.0 and Windows SAPI synthesis to files without playback. Different voices can change results. Do not supply owner audio or infer production accuracy. No package is added to the app.

Windows fallback wake proof: windows_wake_fallback_contract.py takes the pinned Android Zipformer wake asset directory and the same three synthetic WAV inputs. Use a separate process with the existing version-matched Sherpa 1.12.39 Windows Python QA bundle, not a mixed ORT installation. Fresh confirmation on an identical short clip is not the real Android rolling-buffer handoff. No listeners or devices.

Windows wake/dictation handoff: windows_wake_dictation_handoff.py takes the trained wake fixture script path, pinned wake model, synthetic calibration PCM, a synthetic 16 kHz mono PCM WAV, and the existing pinned recognizer runtime/model directories. Use the same fake phrase WAV with and without a pause. Outputs are model hypotheses, not exact golden transcripts. Never use these fixture reads on live microphone data.

Wake idle pacing: windows_wake_paced_cost.py takes the trained model contract script, its pinned model, and the existing synthetic PCM control. After checking those inputs it feeds exactly 250 silent frames at an 80 ms cadence. The fixture uses the existing QA Python environment (including psutil); it adds no dependency to Haley. Results are process CPU and sampled memory on this host, not device battery, live audio load, or native Windows scheduling.
