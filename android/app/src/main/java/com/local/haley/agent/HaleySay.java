package com.local.haley.agent;

import android.app.KeyguardManager;
import android.content.Context;
import android.os.Handler;
import android.os.Looper;
import android.os.PowerManager;

/**
 * Says an answer aloud when neither her screen nor her card is there to say it: a button tapped on
 * her camera or on a part of the screen that was circled, opened from the card. No microphone. The
 * card coming up, another answer or the lock ends it.
 */
public final class HaleySay {
    private HaleySay() { }

    private static final Handler MAIN = new Handler(Looper.getMainLooper());
    private static HaleyVisibleVoice.Engine now;

    public static void say(Context context, String words) {
        final Context app = context.getApplicationContext();
        MAIN.post(() -> {
            stop();
            if (words == null || words.isBlank() || !awake(app)) return;
            if (HaleyAssistantSessionService.sayOnCard(words)) return;
            try {
                final HaleyVisibleVoice.Engine[] mine = {null};
                mine[0] = Class.forName("com.local.haley.agent.PackagedVoiceSession").asSubclass(HaleyVisibleVoice.Engine.class)
                        .getConstructor(Context.class, HaleyVisibleVoice.Callbacks.class)
                        .newInstance(app, new HaleyVisibleVoice.Callbacks() {
                            @Override public void event(String kind, String value) {
                                if ("spoken".equals(kind) || kind.startsWith("speech")) MAIN.post(() -> { if (now == mine[0]) stop(); });
                            }
                            @Override public void stopped(String reason) { MAIN.post(() -> { if (now == mine[0]) now = null; }); }
                        });
                now = mine[0];
                if (!now.startPlaybackOnly(() -> awake(app)) || now.speak(words) == null) stop();
            } catch (ReflectiveOperationException | RuntimeException | LinkageError noVoice) {
                HaleyDiagnostics.line("answer not said: " + noVoice.getClass().getSimpleName());
                stop();
            }
        });
    }

    /** Main thread. */
    static void stop() {
        HaleyVisibleVoice.Engine was = now;
        now = null;
        if (was != null) was.stop();
    }

    private static boolean awake(Context app) {
        KeyguardManager lock = app.getSystemService(KeyguardManager.class);
        PowerManager power = app.getSystemService(PowerManager.class);
        return lock != null && !lock.isKeyguardLocked() && !lock.isDeviceLocked() && power != null && power.isInteractive();
    }
}
