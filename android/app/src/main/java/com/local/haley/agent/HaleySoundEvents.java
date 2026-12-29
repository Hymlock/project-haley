package com.local.haley.agent;

import android.app.*;
import android.content.Context;
import android.os.*;
import java.io.*;
import java.util.*;

final class HaleySoundEvents {
    private static volatile HaleySoundEvents current;
    private final Context app;
    private final HaleySoundWindow window = new HaleySoundWindow();
    private final Handler main = new Handler(Looper.getMainLooper());
    private HaleySoundWindow.Model model;
    private long nextCheck;
    private HaleySensorStore audioStore;
    private final Runnable idle = () -> new Thread(this::release,"haley-tag-release").start();

    private HaleySoundEvents(Context c) { app = c; }

    static boolean available(Context c) {
        try {
            Class.forName("com.local.haley.agent.HaleyTagger", false, c.getClassLoader());
            for (String file : new String[]{"model.int8.onnx.pack","class_labels_indices.csv"}) {
                try (InputStream in = c.getAssets().open("voice/sound-tags/"+file)) {
                    if (in.read() < 0) return false;
                }
            }
            return true;
        } catch (Exception | LinkageError missing) { return false; }
    }

    static boolean permitted(Context c) {
        NotificationManager nm = c.getSystemService(NotificationManager.class);
        if (nm == null || !nm.areNotificationsEnabled()) return false;
        NotificationChannel ch = nm.getNotificationChannel(HaleyBackgroundWakeService.CHANNEL);
        return ch == null || ch.getImportance() != NotificationManager.IMPORTANCE_NONE;
    }

    static synchronized void refresh(Context c) {
        boolean enabled = HaleySensorRecord.live(c).stream().anyMatch(k -> k.startsWith("sound_"));
        if (current != null) {
            HaleySoundEvents old = current;
            current = null;
            HaleySoundTap.lend(null);
            old.main.removeCallbacks(old.idle);
            old.idle.run();
        }
        if (enabled && available(c) && permitted(c)) {
            current = new HaleySoundEvents(c.getApplicationContext());
            HaleySoundEvents listener = current;
            HaleySoundTap.lendStamped(() -> {
                HaleySensorStore.Capture capture = HaleySensorRecord.beginReading();
                return pcm -> listener.accept(pcm, capture);
            });
        }
        HaleySentry.keepNotice();
    }

    static boolean listening() {
        return current != null && HaleyBackgroundWakeService.listening();
    }

    private synchronized void release() {
        window.clear();
        if (model != null) { model.close(); model = null; }
    }

    private synchronized void accept(float[] pcm, HaleySensorStore.Capture capture) {
        if (current != this || !listening()) return;
        try {
            long now = SystemClock.elapsedRealtime();
            if (now >= nextCheck) {
                if (!permitted(app) || !HaleySensorRecord.on(app,"sound_events")) {
                    stop();
                    return;
                }
                nextCheck = now + 500;
            }
            main.removeCallbacks(idle);
            main.postDelayed(idle, 3000);
            if (model == null) model = (HaleySoundWindow.Model)Class.forName(
                "com.local.haley.agent.HaleyTagger").getConstructor(Context.class).newInstance(app);
            if (audioStore == null || !capture.belongsTo(audioStore)) {
                window.replaced();
                audioStore = HaleySensorRecord.store(app);
                if (!capture.belongsTo(audioStore)) return;
            }
            window.feed(pcm, now, capture.token(audioStore), model, audioStore::accepts,
                (key, token) -> current == this && listening() && permitted(app)
                    && HaleySensorRecord.sound(app, key, audioStore, token));
        } catch (Exception | LinkageError | OutOfMemoryError failed) { stop(); }
    }

    private void stop() {
        synchronized (HaleySoundEvents.class) {
            if (current == this) {
                current = null;
                HaleySoundTap.lend(null);
                HaleySentry.keepNotice();
            }
        }
        main.removeCallbacks(idle);
        release();
    }
}
