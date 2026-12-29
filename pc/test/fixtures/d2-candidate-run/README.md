# Isolated D2 candidate test (synthetic records only)

The two files here are templates, not app dependencies. Copy them as restart.dart and pubspec.yaml to a disposable test directory on D:. Put the exact SHA-verified source archives from ../../../SYNC-DESIGN.md there, unpacking only lib, LICENSE and pubspec.yaml into the three path package directories named in the pubspec. The lock resolution used collection 1.19.1, crypto 3.0.7, fixnum 1.1.1, meta 1.18.0, typed_data 1.4.0 and uuid 4.5.3. Use the existing offline cache. Do not wire the scratch package into Haley.

Run dart pub get --offline, then run each command as a separate Dart invocation: dart restart.dart seed, dart restart.dart interrupt, dart restart.dart resume. The receipts directory must be disposable. The final command prints one result per engine and order. No network connection, live memory, or production handling is needed. The narrow projection is a test control, not a privacy implementation.

For the reference-only capacity check, copy reference_delta.dart.txt as reference_delta.dart in the same disposable package. Run dart run reference_delta.dart crdt and dart run reference_delta.dart crdt_lf separately. The payload consists only of synthetic opaque reference IDs, not conversation text. Neither format or library is selected by this comparison.

Append --paged to compare ordered groups of 256 new references per native delta, rejecting scopes above 64 KiB and replaying one page. This is creation and incremental import in memory, not a paged export of existing state, an authenticated resume protocol, or history storage.

Portable preferences: copy preference_merge.dart.txt as preference_merge.dart into the same pinned scratch package and run dart run preference_merge.dart. Only Android enum values and fabricated edits are used. The fixture runs both delivery orders, replays an older edit after reconstructing fresh in-memory replicas, and exercises a test-only allowlist. It does not implement preference persistence, pairing, data migration, or actual UI writeback suppression.

Optional disk round trip: in separate Dart invocations, run preference_merge.dart seed <fresh disposable receipt path> and then preference_merge.dart resume <same receipt>. Use synthetic data only; seed replaces that test file. The resume process loads exact candidate exports from disk, then replays the older snapshot. This is not the persistence adapter or restart of the installed app.
