package com.local.haley.agent;

import android.content.Context;
import android.media.AudioAttributes;
import android.media.AudioManager;
import android.media.AudioPlaybackConfiguration;
import android.os.Handler;
import android.os.Looper;
import java.util.List;

/**
 * Is the phone playing media, a book or a game right now, wherever it goes (the phone's
 * speaker, Bluetooth, the car)? AudioManager.isMusicActive alone missed it: on the RedMagic,
 * Dec 19-23, only 7 of 78 wakes saw media playing while an audiobook played through the car.
 * Android's playback callback lists only players that are really playing (paused ones are left
 * out), so that is followed here and isMusicActive is kept as the second sign. No permission,
 * nothing on screen. Haley's own reading voice counts too: a wake during it is not a clean one.
 */
final class HaleyMediaPlaying {
    private static volatile boolean playing, watching;

    private static final AudioManager.AudioPlaybackCallback CALLBACK = new AudioManager.AudioPlaybackCallback() {
        @Override public void onPlaybackConfigChanged(List<AudioPlaybackConfiguration> configs) {
            playing = anyMedia(configs);
        }
    };

    /** True while media, a book or a game plays. Cheap: reads a flag after the first call. */
    static boolean now(Context c) {
        AudioManager audio = c.getSystemService(AudioManager.class);
        if (audio == null) return false;
        if (!watching) {
            synchronized (HaleyMediaPlaying.class) {
                if (!watching) {
                    try {
                        audio.registerAudioPlaybackCallback(CALLBACK, new Handler(Looper.getMainLooper()));
                        watching = true;
                    } catch (RuntimeException ignored) { /* isMusicActive alone */ }
                }
            }
        }
        return playing || audio.isMusicActive();
    }

    /** Music, videos, books and games; never a ring, a notification, an alarm or navigation. */
    static boolean anyMedia(List<AudioPlaybackConfiguration> configs) {
        if (configs == null) return false;
        for (AudioPlaybackConfiguration config : configs) {
            AudioAttributes what = config.getAudioAttributes();
            if (what != null && media(what.getUsage())) return true;
        }
        return false;
    }

    static boolean media(int usage) {
        return usage == AudioAttributes.USAGE_MEDIA || usage == AudioAttributes.USAGE_GAME
                || usage == AudioAttributes.USAGE_UNKNOWN;
    }

    private HaleyMediaPlaying() {}
}
