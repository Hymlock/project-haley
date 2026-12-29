package com.local.haley.agent;

import android.content.Context;
import android.media.AudioAttributes;
import android.media.AudioFocusRequest;
import android.media.AudioManager;

/**
 * While Haley's card listens, other apps' sound is asked to wait, the way phone assistants do:
 * music or a video from the speaker was heard as the owner's words (owner's phone, Dec 11
 * 7:27 AM: a lyric was taken as a request). Android's own audio focus does it: players pause
 * on a short loss and carry on when it is given back. No permission is involved.
 *
 * A spoken "pause" must not be undone when the card closes, so it turns the short loss into a
 * lasting one; every other player command first gives the sound back, so the code that reads
 * what is playing sees the phone as it really is.
 */
public final class HaleyListenFocus {
    private HaleyListenFocus() { }

    private static AudioFocusRequest held;
    private static boolean playing;

    /** Haley listens: if something is playing, ask it to wait. True when this call did it. */
    public static synchronized boolean hold(Context context) {
        if (held != null) return false;
        AudioManager audio = manager(context);
        if (audio == null || !audio.isMusicActive()) return false;
        AudioFocusRequest ask = request(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT);
        boolean ok = false;
        try { ok = audio.requestAudioFocus(ask) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED; } catch (RuntimeException ignored) { }
        if (ok) { held = ask; playing = true; }
        HaleyAssistantSessionService.panelLog("other sound asked to wait ok=" + ok);
        return ok;
    }

    /** Was something playing when the card opened and asked it to wait? */
    public static synchronized boolean wasPlaying() { return held != null && playing; }

    /** Card closed, or a player command is about to run: the sound carries on. Waits up to [waitMs] for it. */
    public static void giveBack(Context context, long waitMs) {
        boolean was;
        AudioManager audio = manager(context);
        synchronized (HaleyListenFocus.class) {
            if (held == null) return;
            was = playing;
            try { if (audio != null) audio.abandonAudioFocusRequest(held); } catch (RuntimeException ignored) { }
            held = null;
            playing = false;
        }
        HaleyAssistantSessionService.panelLog("other sound given back");
        long until = android.os.SystemClock.elapsedRealtime() + waitMs;
        while (was && audio != null && !audio.isMusicActive() && android.os.SystemClock.elapsedRealtime() < until) {
            try { Thread.sleep(40); } catch (InterruptedException e) { Thread.currentThread().interrupt(); return; }
        }
    }

    /** The owner said pause or stop: what was asked to wait stays stopped. True when something had been playing. */
    public static synchronized boolean keepStopped(Context context) {
        if (held == null) return false;
        boolean was = playing;
        AudioManager audio = manager(context);
        if (audio != null) {
            try {
                // A lasting request tells every waiting player it has lost for good, so none
                // starts again; then nobody holds the sound.
                AudioFocusRequest forGood = request(AudioManager.AUDIOFOCUS_GAIN);
                audio.requestAudioFocus(forGood);
                audio.abandonAudioFocusRequest(held);
                audio.abandonAudioFocusRequest(forGood);
            } catch (RuntimeException ignored) { }
        }
        held = null;
        playing = false;
        HaleyAssistantSessionService.panelLog("other sound kept stopped was=" + was);
        return was;
    }

    /**
     * Android knows a holder by the AudioManager it asked with, and every Context has its own: asked with
     * the card's and given back with the app's, nothing was given back and the music stayed paused
     * after "next track" (emulator, Dec 13). One for all of it.
     */
    private static AudioManager manager(Context context) {
        return context.getApplicationContext().getSystemService(AudioManager.class);
    }

    private static AudioFocusRequest request(int gain) {
        return new AudioFocusRequest.Builder(gain)
                .setAudioAttributes(new AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_ASSISTANT)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build())
                .setOnAudioFocusChangeListener(change -> {
                    // A player took the sound (the owner asked for something to play): nothing is held.
                    if (change == AudioManager.AUDIOFOCUS_LOSS) {
                        synchronized (HaleyListenFocus.class) { held = null; playing = false; }
                    }
                })
                .build();
    }
}
