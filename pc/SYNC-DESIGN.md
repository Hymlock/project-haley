# One Haley sync design v0.4

Design only. Proposed dependency evaluation, not a decision to install. This supersedes the hand-rolled protocol in v0.3; earlier review requirements still apply as acceptance criteria.

## Reuse decision

First proof: [crdt_lf](https://pub.dev/packages/crdt_lf/versions) 5.4.0 candidate, MIT, Dart with Flutter Android and Windows listed. Active but young; pin a reviewed compatible tag and audit transitive notices and tests rather than treating downloads as maturity. Reuse its merge, logical clocks, version negotiation/diffs and snapshot/restore. Its [socket companion](https://pub.dev/packages/crdt_socket_sync) documents reconnect and a dart:io host; investigate embedding the host in Haley Windows over the already reviewed authenticated channel with no separate service or relay. Do not copy the open-room sample. If the companion cannot meet existing transport, backpressure and privacy gates, reuse only its suitable library interfaces. [Persistence](https://pub.dev/packages/crdt_lf_persistence) intentionally stores changes and snapshots; standard plaintext persistence is not acceptable. Prove storage and key removal, including queued data after a long disconnect, before accepting the engine. No dependency can be selected for release on docs alone.

Runner-up: [cr-sqlite](https://github.com/vlcn-io/cr-sqlite), MIT, release page leads with [0.16.3](https://github.com/vlcn-io/cr-sqlite/releases). Offline state-based SQLite replication and Windows library are attractive. More integration risk: verify Android ABI/extension loading in the actual Flutter SQLite build, encrypted storage compatibility, sporadic tagged releases versus source activity, at-rest deletion against database/WAL/index, bounded transfer and reconnect. A winning cell value is not a built-in audit of alternate values.

Other candidates:
- [Cachapa crdt](https://pub.dev/packages/crdt/versions) 5.1.3 and [sqlite_crdt](https://pub.dev/packages/sqlite_crdt/versions) 3.0.4; [sql_crdt](https://pub.dev/packages/sql_crdt) 3.0.3. Simple HLC merge, no external server requirement for merge; older package releases and native SQLite path needs validation. [SQL engine docs](https://github.com/cachapa/sql_crdt) explicitly say deleted rows may retain their fields. Plain usage fails forget; it also overwrites competing values on one key. Transport and storage adapters still needed. Verify component licenses individually (published sql_crdt license Apache-2.0; only assume compatible for a GPLv3 distribution after actual project/dependency review).
- [Automerge](https://automerge.org/) retains full document history by design, though it [exposes concurrent alternatives](https://automerge.org/docs/reference/documents/conflicts/). Not a fit for a single sensitive history document without an independently proven deletion design. No maintained first-party Dart Android/Windows distribution verified; native binding/storage/transport work remains.
- [y_crdt](https://pub.dev/packages/y_crdt) uses native WASM glue; [yjs_dart](https://pub.dev/packages/yjs_dart/versions) is a separate pure Dart port. [Yjs](https://github.com/yjs/yjs) has garbage collection, but that does not establish removal from persisted update blobs, snapshots or an offline peer. Neither binding verified for scoped purge and clean reconnect. Do not adopt for rich collaborative editing we do not need.
- [PowerSync](https://pub.dev/packages/powersync) supports Android and Windows and local encryption options but needs a source database and sync service. [Electric Sync](https://electric.ax/docs/sync/) is the read path from Postgres. Neither fits direct two-peer LAN without that backend.
- [Couchbase Lite for Dart](https://cbl-dart.dev/) has Android/Windows support, encrypted storage and peer replication, but [direct peer sync is Enterprise](https://cbl-dart.dev/data-sync/peer-to-peer/websocket/); do not assume the commercial runtime can ship under current terms or that purge replicates.
- [Syncthing](https://github.com/syncthing/syncthing/releases) is a separate file sync engine, not an embedded record merger. [It makes conflict files](https://docs.syncthing.net/users/syncing); no safe per-turn purge by itself. Consider separately only if the owner asks to sync generated files.

## Product and proof gates

Pair once in person, authenticate both devices, show the fixed shared allowlist at pairing, and do not add a category picker or routine approval. The first merge joins both stores automatically; later merges resume automatically when Haley opens on Android and Windows Haley is reachable on the approved LAN, even if its window is minimized. Offline remains fully usable. Any Android foreground wake-service integration or background sync when the apps are closed is outside this proof; no Android service, Android manifest, public bind, or firewall change. Show Last synced / pending / reason and an Unpair control. A disconnection or identity event must not bring back deleted data.

Shared: approved memory, owner-approved bounded personality, approved portable settings (display name, locale, measurement units, response verbosity, tone preset pending schema review), full conversation text incrementally, and inert workflow definitions. No raw audio or generated file bytes; use bounded opaque references, no local paths or payload in their place. Whether attachments themselves travel is a separate owner choice. No keys, location/file access grants, native permissions or workflow approvals sync. Received workflows are off by default; activation is per device, pinned to the approved immutable definition. Text cannot grant power or trigger execution.

Preserve both edits in genuine conflicts without waiting for a user choice: library merge handles independent immutable record variants; Haley projects the same working value from unretired alternatives on both devices, and later corrections retire alternatives. Do not accept single-key last-writer-wins for facts or personality when it silently overwrites a concurrent edit. Prove this small schema and the engine's set/deletion behavior before implementation; fall back to no engine rather than quietly drop edits. Near-duplicates remain separate; exact dedup only for proven equivalent identity/meaning and scopes, retaining origins. A forget after pairing must apply to all known linked IDs; a memory forgotten before pairing cannot be matched to an independently created copy on the other device without a retained fingerprint, so that independently created copy may remain.

No readable history in the engine, transfer queue, indexes or undo. Evaluate keeping sensitive payloads out of replicated structures as readable text, storing only encrypted per-record payloads with separate revocable local key material, and replicating content-free deletion markers that defeat stale edits and restored backups. Authenticated peer may read allowed live content; no cloud trust assumption. Do not put recoverable keys next to old ciphertext or in archived snapshots; prove actual storage/WAL, old snapshot and key disposal with a synthetic canary, including interrupted after deletion and re-pair. No tombstone compaction in v1. Encrypted local rollback at most seven days; unpairs and affects only that device; new ID at restoration; never rolls back deletes. Clear conversation and forget individual turn must both work. No forensic guarantee or promise about inaccessible third-party backups.

Scheduling: deletion/revocation controls first so stale payload is never delivered ahead of a known forget. Then approved memory, personality and portable settings; then full conversation text, newest visible thread windows first without skipping older records. Inert workflow definitions are small record metadata, not executions. Use dependency-aware scheduling at bounded page boundaries: prioritize newer user-visible history, but keep durable older-page checkpoints and prevent permanent starvation. Reconnect resumes or safely retries interrupted pages without duplicates. Verify the candidate supports these classes (separate bounded streams or equivalent) without breaking underlying causal/apply order. Small previews and full files are two optional, separable lanes after text, disabled pending explicit owner direction on media scope. If approved, keep full files out of the record engine, prefer recently used items on approved Wi-Fi, resume chunks, apply file deletion to managed copies, and defer large files or fetch on open under a size policy. Never delete source files outside Haley's approved managed scope.
Initial test budgets, not product limits or benchmarks: 64 KiB decoded text chunks, 1 MiB maximum uncompressed page and up to 128 frames per page, one page in flight per direction, backpressure and resumable checkpoints; no total conversation length cap imposed by paging. A 256 KiB code-heavy turn spans four chunks; reassemble and validate atomically, with incomplete staging bounded and scrubbed on deletion. No partial turn visible. Load-test an initial 20,000 x 2 KiB turn dataset (~39 MiB before metadata) and subsequent one-turn resend/reconnect. Split larger turns without truncation; reject unsupported payloads explicitly. Use engine replication/paging if it can satisfy these requirements without persisting readable historical copies.

Mutual peer authentication, native TLS and exact pinned SPKI, short code bound to both keys, no data before auth, one active connection, local key custody, bounded pairing attempts and private LAN only remain from v0.3. Validate EC key path on both real platforms before depending on it. Do not assume library examples provide authentication, key protection or pairing. No new firewall rules; owner controls access and explicitly opts into any startup/background behavior. No downloads, builds, network activation, code changes, or phone work in this pass.

## Local Windows entry-point preflight (Dec 9)

This is a source-only gap inventory, not a new architecture decision. The dedicated PC preview at 8f76b56 boots only its Flutter shell in host tests. The Android entry sequence checked at d167d97 wires mobile-native bridges, overlay and wake handlers as part of startup; copying it as-is does not establish Windows parity. Keep either D1 layout reversible until the owner decides; the first local demo can exercise the existing PC shell without connecting a phone.

| Area | Existing seam to reuse | Windows first evidence |
|---|---|---|
| Startup and settings | App boot, preference service, global Online gate and theme | Start Windows in offline mode; initialize common settings before any feature that can make outbound requests. Confirm startup calls no Android overlay, companion, SMS, accessibility or wake channels. Keep optional external control/remote chat startup separate. |
| Local models | Existing on-device model contract and bring-your-own-weights plan | Verify one already provisioned model with a known local prompt, no web or model download performed by startup. Missing model must leave the shell usable with a clear setting, not a false offline response. |
| Documents, permissions and secrets | Existing typed file/provider contracts | Select an owner-approved scratch directory through Windows APIs; Android URI permissions and phone file access do not transfer. Do not wire phone debugging or secret stores for first boot. |
| Cross-device state | Shared portable record contracts from the existing plan | Test synthetic formats and deletion/restart invariants first. Device-local options, protected stores and authority stay local. No real-data migration, LAN pairing or installer sign-off implied by shell tests. |

Visual Studio x64 build tools and Windows SDK 10.0.26100.0 were detected locally; no Windows executable was built. A future build needs a dedicated D: lane, exact source revision and dependency receipt, and a separate launch/installer result.
### Reuse checkpoint: Windows offline text (source review at 5ae226b)

- Android currently builds bounded role-tagged text in `AiService._embeddedPlainChat`, then calls the Android-only `com.local.haley/embedded_chat` channel. The Java `LocalChat` class and `android/native-chat/chat.cpp` are JNI, and the build config is tuned for Android ARM/OpenCL. Do not copy the Android runner or invoke that channel on Windows.
- Reuse the existing pinned llama.cpp source line (`b12966` in the native README) and the existing GGUF model choice; compare the checked-out archive hash against the documented receipt before any build. The Windows adapter is still a proposal: isolate portable persona/message handling from the Android transport, and use an in-process Windows native adapter or a private child process over standard I/O. Prefer an established upstream entry point over rewriting inference. No listener or cloud call is needed for the local smoke.
- First proof is typed text only. Exercise one synthetic question with networking disabled and the existing model in a user-selected location, verify missing/invalid model, cancel an in-flight request, and verify that a late result cannot overwrite the next turn. Keep memory, document effects, online providers, mic startup and phone debugging out of this first proof. Log timing/status only, not text or model payloads. This checkpoint is independent of the two-library sync comparison and is not evidence that Windows inference or sync already works.

### D2 first live library comparison (Dec 10, synthetic, no transport)

Both archives were verified against the official pub.dev registry SHA-256 values before unpacking. This comparison used crdt 5.1.3 and crdt_lf 5.5.0 (the later fixture pin; the v0.4 discovery text above references an earlier pin), with hlc_dart 1.2.0 and offline-resolved support packages. Source and manifest references: [crdt](https://pub.dev/api/packages/crdt/versions/5.1.3), [crdt_lf](https://pub.dev/api/packages/crdt_lf/versions/5.5.0), [hlc_dart](https://pub.dev/api/packages/hlc_dart/versions/1.2.0).

| Package | SHA-256 |
| --- | --- |
| crdt 5.1.3 | 5709bbb4bb6f1b7e08fa1a3896070adec870ed4029c5b5da6fb30fa3c501cb65 |
| crdt_lf 5.5.0 | 7e4d18069b7f5aee9db7b4e53c82d7e91bbc09b65c3f004b5cea606a45fc25ee |
| hlc_dart 1.2.0 | b6e798b4fe648fa1a054a9541238e28ba6fe2e6fe28d7d7a2d13ca893187a127 |

Dart scratch harness on D: used M-01 and M-03 from the fixture manifest with inert values. Two fresh in-memory replicas per library accepted two older change exports, a later stale edit, and a deletion plus a distinct ID-only forget marker. Both libraries converged with the forgotten record **present in raw map state** in both orders, while a deliberately separate, test-only projection hid it and preserved M-03 in all four checks. These were changeset/history exports, not on-disk backups or crash restore. The test projection demonstrates why the production design cannot rely on a native map delete, and it does not prove key disposal, storage or outbound erasure.

Neither engine is cleared for release and neither was added to Haley. Next: compare the real candidate checkpoint paths through serialization, process restart and old-store import; assert the forgotten canary is excluded before materialization and from outbound bodies, not merely hidden from view. Preserve a live-data positive control. Run this with no pairing, listener or real history. Keep the Windows native preview a separate check.

### D2 serialization and restart checkpoint (Dec 10)

The reproducible scratch recipe is in [d2-candidate-run](test/fixtures/d2-candidate-run/README.md). Three separate Dart processes seeded two old exports, persisted an intermediate receiver state, then reopened that checkpoint and finished the merge. crdt used its JSON changeset reader; crdt_lf used binary changes and its native binary snapshot restore. Four combinations ran: both exact libraries, each with deletion first and data first. All four kept the unrelated live record and the separate content-free marker. All four still exposed the stale body in the raw map, its serialized checkpoint and the raw outbound changes. The test-only filtered outbound view kept the survivor and excluded the stale body; it did not alter native persistence.

**Decision:** neither native record store, history nor raw changes export may carry readable Haley memory or be used as the source of what is safe to publish. A reuse candidate can still reconcile opaque references or explicitly non-sensitive metadata. To clear D2, verify the approved record layer independently denies forgotten records before decrypting or exporting bodies, and that a failed or interrupted deletion cannot certify recovery. This run was a controlled interruption between processes, not a power-loss, encryption, key-destruction, phone, LAN or Windows app launch test.

### Windows offline text runner smoke (Dec 10; outside the preview UI)

The prior existing llama-completion artifact was ELF for Android. Reused the exact cached llama.cpp b12966 source archive (SHA-256 DF8820B5A0BFBB819B41AA3D1B71940DB3D3462DCA2A9D92F693AA5E9C9FFC24) without editing it. MSVC 2022 x64 Release, only llama-completion target, build output on D:. CMake: FETCHCONTENT_FULLY_DISCONNECTED=ON; LLAMA_BUILD_TOOLS=ON; BUILD_SHARED_LIBS, GGML_NATIVE, GGML_OPENMP, GGML_CUDA, GGML_VULKAN, GGML_OPENCL, LLAMA_OPENSSL, LLAMA_BUILD_TESTS, LLAMA_BUILD_EXAMPLES, LLAMA_BUILD_SERVER and LLAMA_BUILD_MTMD all OFF. Runner SHA-256 FD111F7D30B099AE1CEEAE3BFD570E67B68B43837643CCA07BDB106CF50FA2F2.

[Offline smoke script](test/fixtures/offline-text-smoke.ps1) checked the preexisting Qwen3-4B-Instruct-2507 Q4_K_M baseline model (SHA-256 3605803B982CB64AEAD44F6C1B2AE36E3ACDB41D8E46C8A94C6533BC4C67E597). The stock runner was invoked with its offline option, explicit local weights, CPU-only, no conversation, no prompt display, and a three-token cap. It rejected a missing file with a nonzero exit code and returned the expected 4 on the synthetic valid run. Whole child-process wall time was 3.834 seconds on that one run, not time to first token, performance guidance, or an Android comparison. No server target, model download, personal input, phone work or live sync.

This verifies the reusable local runtime, not a chat feature in Haley. Next adapt the shared response contract to a private local process or direct adapter, test cancellation and isolation between requests, then wire only a typed test surface into the Windows preview. The host bench uses an existing baseline weight; it does not choose the final Android or PC model and models remain external.

### Windows text job boundary (host test, no UI exposure)

The offline executable smoke uses a synthetic prompt on the command line only. Do not use command-line arguments or a temporary plaintext file for personal text. At the pinned source, the stock completion tool's plain prompt option accepts an argument or a readable file. The next real adapter should call the same pinned library in process or through a fixed framed stdin/stdout helper; review memory and logging in that adapter before users can type personal text. No local HTTP endpoint is needed.

The PC-only Dart session now defines a bounded single-job text contract. It hides backend errors, prevents a cancelled or timed-out answer from being displayed, and keeps the slot busy until the backend confirms settlement. Host tests use a synthetic backend. The session does not yet start a model, export records, or change the preview screen.

The private pipe adapter now sends a bounded UTF-8 request only on standard input, closes input to mark the end, drains stderr without retaining it, bounds/validates stdout, and waits for the same child to settle. Four new host tests and a separate Windows OS smoke with a synthetic Dart child passed. The worker executable for real llama inference is not yet wired; no user text, model process, UI launch, network listener, Android build or installer was involved in this pipe check.

### Windows model over the private pipe (Dec 10; synthetic, no UI)

Added a separate Windows x64 helper linked to the same static pinned llama.cpp and CPU libraries. CMake adds the target with CMAKE_PROJECT_TOP_LEVEL_INCLUDES pointing at pc/native/LocalTextTarget.cmake without editing the unpacked upstream source. The helper accepts only a local model path on its command line, consumes a bounded UTF-8 stdin request, applies the GGUF chat template, and returns bounded UTF-8 answer bytes only on stdout. No listener, downloads, startup permissions or prompt files. Adapter and helper do not log request/response text. The release build on D: linked successfully and used the same verified baseline weights; helper SHA-256 20A81F587354663F0888CE0DCA4E9CA95474E4E374950C9CDA7DE9DEC8F59F72. Upstream MSVC duplicate-name warning remains a reproducibility item before release.

The reproducible native_model_pipe_smoke.dart fixture drove the actual Dart backend and Windows helper: missing weights rejected, early cancellation rejected before a fresh child, and the synthetic UTF-8 request returned exactly 4. All three steps together took 3.890 s on this run. This is not confirmation of cancellation mid-inference, general response quality, Internet-disconnected device testing, or preview UI integration. Before an interactive build, pin the executable location, keep model provisioning separate, verify cancellation after the child receives input, and keep preview text ephemeral. No live sync or Android lane changes.
Follow-up on the same executable: sending input and closing the pipe, then cancelling, stopped that actual owned child with a nonzero exit and no accepted answer. A separate fresh child then returned the expected 4. The combined synthetic run took 3.781 seconds. This proves cancellation after dispatch, not that model generation had reached any specific stage.

### Gated Windows text screen (host test only)

The Windows shell can now display a typed local preview when a backend is explicitly supplied. Unconfigured startup still shows the original offline development shell. The preview keeps only the current answer, cancels on close, never starts sync or app actions, and shows a plain failure instead of a cloud fallback. All 18 Flutter host tests passed, including two new screen tests with a synthetic backend. The compiled preview still needs a safely configured real helper launcher and a Windows entry-point smoke.

### Opt-in Windows preview launcher

The preview uses a compile-time flag and an explicit development launch argument, verifies the exact helper digest from its own runtime directory, and requires an explicit fully-qualified external model path. No PATH search, caller-selected executable, inherited application environment, or model command-line prompt. It passes only SystemRoot to satisfy the Windows process launcher. Runtime helper hash and path checks are development safeguards, not a replacement for signed binaries and restrictive installation ACLs. Model hash was verified by the synthetic test setup; this is not production provisioning.

The compiled Windows Dart smoke fixture used the same launcher as the app. Missing weights and a replaced helper were denied, while the exact helper and verified external model answered 4. Flutter analyzer and 20 host tests passed; native Flutter window and interactive typed submit remain separate.

### Windows opt-in preview build receipt (Dec 10)

Exact source 3de21f2, isolated D: scratch staging from tracked pc/ files. Flutter 3.44.9, offline lockfile enforcement, Windows x64 Release, HALEY_WINDOWS_LOCAL_PREVIEW=true, 47.7 seconds. Haley.exe SHA-256 B1C32DAB155154A04E64962D23588A3FC9C9F61A8B81F464A9FA7452722A1946. Staged the already verified helper next to the app in runtime/. Model artifacts are not in this output and were not copied. The native window smoke fixture started both with no arguments and with the explicit preview/model arguments; in both cases the exact process had a responsive Haley window, no model child was observed on startup, and it exited cleanly. That test did not click Ask. The separately compiled launcher used the same source path and passed two failure cases and a real synthetic answer; host widget tests supplied the fake backend. Next checkpoint is a real typed submit/cancel in the built UI, not another unconfigured boot or a claim of installer readiness.

### D2 synthetic recovery status (Dec 10)

The two exact pinned CRDT versions failed the readable-memory boundary in
their own stores and exports. Neither was selected or added to Haley.
The [synthetic recovery guard](test/fixtures/README.md) now passes process
interruptions, rollback, a stale pairing generation, incomplete and
unsolicited checkpoints, and a ledger larger than 5,000 entries. It does
not provide the independently current authenticated recovery checkpoint
that it assumes. That remains the next design review gate. Do not treat
this fixture as authorization to connect the app, bind a listener, or
copy conversations. If both restored replicas lack separate current
evidence, keep automatic catch-up suspended while local offline use
continues. The existing PC master plan section 30.1 tracks the release gate.


#### Reject ready-to-publish work after a forget operation

A check before retrieval does not protect a stale result already awaiting
publication. Bind the requested record and current pairing generation,
ledger revision and readiness to the operation. Revalidate at the actual
publication boundary for UI, model context, and outbound sync, not merely
when enqueueing. A barrier must serialize the check and final local
handoff with invalidation; avoid holding a database transaction across
blocking inference or network I/O. On catch-up or forget, drop pending
outbound frames, invalidate/cancel affected operations before the user
sees deletion acknowledged, and retry permitted work from a fresh read.
Already delivered material cannot be recalled. Audit actual render,
dispatch and transport queues before promoting the gate.

The SQLite test under pc/test/fixtures models the publication boundary
with a synthetic local receipt only. It blocks an already-read ID during
catch-up and after deletion, rejects a stale control snapshot, and allows
the unaffected control only with a fresh checkpoint. No production
publisher, network, encryption, or content removal was tested.
