import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

// The kept chat model rests between answers: its mapped file is let go from the model process so the
// phone's memory guard ("pss exceed", RedMagic Dec 30) does not kill it, and is read back in before it
// counts as ready. These are the rules that keep that safe.
void main() {
  final engine = File('android/native-chat/chat.cpp').readAsStringSync();
  final chat = File('android/app/src/main/java/com/local/haley/agent/LocalChat.java').readAsStringSync();

  String body(String src, String name) {
    final at = src.indexOf(name);
    expect(at, greaterThan(0), reason: name);
    return src.substring(at, src.indexOf('\n}\n', at));
  }

  test('pages are let go only while the engine is free, and only from read-only file ranges', () {
    final drop = body(engine, 'LocalChat_dropModelPagesNative');
    expect(drop, contains('std::try_to_lock'));
    expect(drop, contains('if (!lock.owns_lock()) return -1;'));
    expect(drop, contains('MADV_DONTNEED'));
    final ranges = body(engine, 'modelRanges(const std::string &path)');
    expect(ranges, contains("perms[1] != '-'"), reason: 'never a writable mapping');
    expect(ranges, contains("perms[3] != 's'"), reason: 'only the shared file mapping, never private memory');
    expect(ranges, contains('want_inode'), reason: 'the same file, not one of the same name');
    expect(ranges, contains('/proc/self/maps'));
  });

  test('reading back in never runs beside an answer', () {
    final pagesIn = body(engine, 'LocalChat_modelPagesInNative');
    expect(pagesIn, contains('std::try_to_lock'));
    expect(pagesIn, contains('MADV_WILLNEED'));
    expect(pagesIn, contains('pread('), reason: 'a plain read when the hint does nothing');
  });

  test('a release wins over a call that was running: freeing stops every job and nothing marks the model kept after it', () {
    expect(engine, contains('cancelEpoch.load() != epoch'));
    expect(File('android/app/src/main/java/com/local/haley/agent/HaleyModelHost.java').readAsStringSync(), contains('LocalChat.cancelAllNative()'));
    expect(chat, contains('if (releases != since) { clearResidentStatus(); return false; }'));
    expect(RegExp(r'keptSince\(since').allMatches(chat).length, 4);
    expect(chat, contains('if (!HaleyModelHost.Client.freeAndWait(context)) return null;'), reason: 'hearing never loads beside it');
    expect(chat, contains('if (compact != null && !HaleyModelHost.Client.freeAndWait(context))'), reason: 'nor the planner');
  });

  test('the rest is put off by every call, waits when busy, and happens only in the model process', () {
    expect(chat, contains('if (inHost && ms > 0) { if (idleRelease != null) idleRelease.cancel(false); idleRelease = null; restPages(); return; }'));
    final rested = body(chat, 'private static void rested()');
    expect(rested, contains('if (!inHost) return;'));
    expect(rested, isNot(contains('|| !chatResident')), reason: 'a stopped call clears it while the model stays loaded (killed at 6.4 GB, Dec 31)');
    expect(chat, contains('if (inHost) restPages(); // whatever the call'));
    expect(chat, contains('if (!inHost || job.wasStopped()) return; // the engine says'));
    expect(rested, contains('if (!SLOT.claim(0)) { restPages(); return; }'), reason: 'the drop holds the slot');
    expect(rested, contains('if (freed < 0) { restPages(); return; }'));
    expect(chat, contains('if (chatResident && inHost) pagesInSoon();'));
    expect(chat, contains('t.join(PAGES_IN_HOLD_MS)'), reason: 'never twenty seconds of silence');
  });
  test('after a rest every call reads the pages back in first, and every call, failed too, rests after', () {
    final host = File('android/app/src/main/java/com/local/haley/agent/HaleyModelHost.java').readAsStringSync();
    expect(host, contains('if (!"warm".equals(op) && !"rephrase".equals(op) && !replaces) LocalChat.beforeHostCall(this, job);'));
    expect(host, contains('LocalChat.stopPagesIn(); // a read-in for it ends too'));
    expect(chat, contains('if (job.wasStopped()) { stopPagesIn(); break; }'), reason: 'stop ends the wait at once');
    expect(chat, contains('if (rest != null) rest.cancel(false); } // no drop now'));
    expect(chat, contains('boolean read = free < 0 || free > missing + ROOM_MARGIN;'), reason: 'room for what is missing, not the whole file');
    expect(chat, contains('" path=" + (read ? "read" : "hint")'), reason: 'the path taken is logged');
    expect(engine, isNot(contains('pagesInStop.store(false)')), reason: 'a read never clears its own stop');
    expect(engine, contains('const auto stopped = [&] { return pagesInGen.load() != gen; };'));
    final fin = host.indexOf('running.remove(token);');
    expect(host.substring(fin, fin + 600), contains('LocalChat.afterHostCall();'));
    expect(chat, contains('pagesRested = true;'));
  });
  test('a read-back asks for whole 8 MB pieces, never page runs, and a call waits at most 8 s for it', () {
    final engine = File('android/native-chat/chat.cpp').readAsStringSync();
    expect(engine, contains('constexpr size_t PIECE = 8u << 20;'));
    expect(engine, contains('constexpr size_t AHEAD = 16;'));
    expect(engine, contains('if (Clock::now() >= until || stopped()) break;'));
    expect(engine, contains('while (r < 0 && errno == EINTR);'));
    // Through the mapping, held, so the phone's reclaim cannot take the pages straight back (Dec 31).
    expect(engine, contains('if ((b / page & 255) == 255 && stopped()) break;'));
    expect(engine, contains('std::unique_lock<std::mutex> held(inference, std::try_to_lock);'));
    // Anyone who needs the model stops a read-back that holds it first (review Dec 31).
    expect('pagesInGen.fetch_add(1);  // whoever needs the model next goes first'.allMatches(engine).length, greaterThanOrEqualTo(6));
    expect(chat, contains('int wait = read ? PAGES_IN_CALL_MS : 0;'));
    expect(chat, contains('static final int PAGES_IN_CALL_MS = 8_000;'));
  });
}
