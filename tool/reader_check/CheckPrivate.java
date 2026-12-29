package com.local.haley.agent.reader;

import android.app.KeyguardManager;
import android.content.Context;
import android.media.AudioTrack;
import android.os.PowerManager;
import java.lang.reflect.Field;
import java.util.List;

/** Runs production reader state transitions with host-only simulated Android state. */
public final class CheckPrivate {
    private static void check(boolean ok, String why) { if (!ok) throw new AssertionError(why); }

    private static Field field(String name) throws Exception {
        Field f = HaleyReader.class.getDeclaredField(name);
        f.setAccessible(true);
        return f;
    }

    private static AudioTrack source(HaleyReader reader, boolean named, int run) throws Exception {
        field("rememberCurrent").set(reader, named);
        field("key").set(reader, "synthetic");
        field("title").set(reader, "Fixture title");
        field("parts").set(reader, List.of());
        field("state").set(reader, HaleyReader.State.PAUSED);
        field("run").set(reader, run);
        field("ahead").set(reader, new ReadAhead(1, 1, 1f, (i, s) -> null));
        var track = new AudioTrack();
        field("track").set(reader, track);
        return track;
    }

    private static void screenOff(HaleyReader reader) throws Exception {
        HaleyReader.class.getDeclaredMethod("screenOff").invoke(reader);
    }

    public static void main(String[] args) throws Exception {
        var app = new Context();
        var reader = HaleyReader.get(app);
        var lock = app.getSystemService(KeyguardManager.class);
        var display = app.getSystemService(PowerManager.class);

        var lockedAudio = source(reader, false, 17);
        lock.locked = true;
        reader.resume(); // equivalent to a locked media or headset Play callback
        check(reader.state() == HaleyReader.State.IDLE, "Play at the lock screen resumed private words");
        check(lockedAudio.flushes == 1 && field("parts").get(reader) == null, "private samples and text remained");
        lock.locked = false;
        reader.resume();
        check(reader.state() == HaleyReader.State.IDLE, "unlock automatically recovered a discarded source");

        display.interactive = false;
        var queuedAudio = source(reader, false, 18);
        var mayPlay = HaleyReader.class.getDeclaredMethod("mayPlay", int.class);
        mayPlay.setAccessible(true);
        check(Boolean.FALSE.equals(mayPlay.invoke(reader, 18)) && queuedAudio.flushes == 1,
              "worker kept private audio when the display went off before the broadcast");
        var offAudio = source(reader, false, 20);
        screenOff(reader);
        check(reader.state() == HaleyReader.State.IDLE && offAudio.flushes == 1, "screen off did not stop and flush");
        check(field("ahead").get(reader) == null && field("title").get(reader) == null, "transient buffer or title survived");

        var savedAudio = source(reader, true, 25);
        screenOff(reader);
        check(reader.state() == HaleyReader.State.PAUSED && savedAudio.flushes == 0, "screen off affected an opened book");
        reader.resume();
        check(reader.state() == HaleyReader.State.PLAYING, "named-book lock-screen Play stopped working");

        display.interactive = true;
        var newer = source(reader, false, 30);
        var discard = HaleyReader.class.getDeclaredMethod("discardTransient", Integer.class);
        discard.setAccessible(true);
        check(Boolean.FALSE.equals(discard.invoke(reader, 29)) && newer.flushes == 0 && reader.active(),
                "old private callback cleared the newer active read");
        reader.stop();
        reader.resume();
        check(reader.state() == HaleyReader.State.IDLE && newer.flushes == 1, "explicit Stop could be reversed by Play");
        // This pending request belongs to the common Flutter/native reader bridge.
        var text = HaleyReaderChannel.class.getDeclaredField("TEXT");
        text.setAccessible(true);
        var pending = (HaleyReaderTextRequest) text.get(null);
        long started = pending.begin(123L);
        reader.stop();
        check(!pending.claim(started, 124L), "native Stop left an admitted Flutter source able to play");

        long pausePending = pending.begin(123L);
        reader.pause();
        check(!pending.claim(pausePending, 124L), "native Pause left pending source able to start playing");

        long wordsPending = pending.begin(123L);
        lock.locked = true;
        check(reader.handle("stop reading") != null && !pending.claim(wordsPending, 124L),
              "native explicitly stopped reading but did not stop the deferred source");
        lock.locked = false;
        System.out.println("13 production reader privacy transitions passed with host Android stubs");
    }
}
