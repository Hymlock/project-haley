package com.local.haley.agent;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.content.Context;
import java.util.HashMap;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.atomic.AtomicInteger;

/**
 * One place every long job reports to, so the owner can see that Haley is working and how far
 * along she is: a quiet notification with Android's own progress bar (a moving bar when the
 * engine cannot say how far it is), and {@link #current} for Haley's screen and card.
 * A job opens it with {@link #start}, tells it {@link #set} as it goes, and closes it.
 */
public final class HaleyProgress implements AutoCloseable {
    private static final String CHANNEL = "haley_progress";
    private static final AtomicInteger IDS = new AtomicInteger(4200);
    private static volatile HaleyProgress latest;
    private static final Map<String, HaleyProgress> BY_JOB = new ConcurrentHashMap<>();
    private static final java.util.Set<HaleyProgress> OPEN = java.util.Collections.newSetFromMap(new ConcurrentHashMap<>());

    /** Once when Haley starts: a bar left up by a Haley the phone shut down tells of work nobody does. */
    public static void clearLeft(Context c) {
        try {
            NotificationManager nm = c.getSystemService(NotificationManager.class);
            if (nm == null) return;
            for (android.service.notification.StatusBarNotification n : nm.getActiveNotifications())
                if (CHANNEL.equals(n.getNotification().getChannelId()) && OPEN.stream().noneMatch(p -> p.id == n.getId())) nm.cancel(n.getTag(), n.getId());
        } catch (RuntimeException ignored) { }
    }

    private record Sample(int done, int total, String text) {}

    private final Context app;
    private final int id = IDS.incrementAndGet();
    private final String title, jobId;
    private final long began = android.os.SystemClock.elapsedRealtime();
    private volatile Sample sample = new Sample(0, 0, "");
    private volatile boolean open = true;
    private long shownAt;

    private HaleyProgress(Context c, String title, String jobId) {
        app = c.getApplicationContext();
        this.title = title;
        this.jobId = jobId;
    }

    public static HaleyProgress start(Context c, String title) { return start(c, title, null); }

    /** Associate this existing producer bar with the exact queue job, if it has one. */
    public static HaleyProgress start(Context c, String title, String jobId) {
        HaleyProgress p = new HaleyProgress(c, title, jobId);
        if (jobId != null && !jobId.isEmpty()) BY_JOB.put(jobId, p);
        latest = p;
        OPEN.add(p);
        p.show();
        return p;
    }

    /** [total] 0 means the engine cannot say how far it is: the bar just moves. */
    public void set(int done, int total, String text) {
        if (!open) return;
        Sample next = new Sample(done, total, text);
        boolean same = next.equals(sample);
        sample = next;
        // Android drops updates that come faster than a few a second.
        long now = android.os.SystemClock.elapsedRealtime();
        if (!same && now - shownAt >= 400) show();
    }

    private void show() {
        shownAt = android.os.SystemClock.elapsedRealtime();
        try {
            NotificationManager nm = app.getSystemService(NotificationManager.class);
            if (nm == null) return;
            if (nm.getNotificationChannel(CHANNEL) == null) {
                nm.createNotificationChannel(new NotificationChannel(CHANNEL, "Haley working", NotificationManager.IMPORTANCE_LOW));
            }
            final Sample shown = sample;
            final int total = Math.max(shown.total(), 0);
            Notification.Builder b = new Notification.Builder(app, CHANNEL)
                    .setSmallIcon(com.privateagent.private_agent.R.drawable.ic_haley)
                    .setContentTitle(title)
                    .setContentText(shown.text())
                    .setOngoing(true)
                    .setOnlyAlertOnce(true)
                    .setUsesChronometer(true)
                    .setWhen(System.currentTimeMillis() - (android.os.SystemClock.elapsedRealtime() - began))
                    .setProgress(total, Math.max(0, Math.min(shown.done(), total)), total == 0);
            nm.notify(id, b.build());
        } catch (RuntimeException notAllowed) { /* no notification permission: the screen still shows it */ }
    }

    public boolean isOpen() { return open; }

    @Override public void close() {
        if (!open) return;
        open = false;
        OPEN.remove(this);
        if (jobId != null && !jobId.isEmpty()) BY_JOB.remove(jobId, this);
        // Another job may still be going: its bar takes over.
        if (latest == this) latest = OPEN.stream().findFirst().orElse(null);
        try {
            NotificationManager nm = app.getSystemService(NotificationManager.class);
            if (nm != null) nm.cancel(id);
        } catch (RuntimeException ignored) { }
    }

    /** The job in progress for Haley's own screen: empty when nothing long is running. */
    public static Map<String, Object> current() { return snapshot(latest); }

    public static Map<String, Object> current(String jobId) {
        return snapshot(jobId == null ? null : BY_JOB.get(jobId));
    }

    /**
     * Everything with a progress bar that is not a step of the queue already, for the queue card
     * (owner, Dec 8: "anything that has a progress bar or progress indicator should be included in
     * the Cue card menu"): title, text, done, total, seconds, key, and stop when it can be stopped.
     * Reads Android's download list, so not on the main thread.
     */
    public static java.util.List<Map<String, Object>> others(Context c) {
        java.util.List<HaleyProgress> open = new java.util.ArrayList<>(OPEN);
        open.sort(java.util.Comparator.comparingInt(p -> p.id));
        java.util.List<Map<String, Object>> out = new java.util.ArrayList<>();
        for (HaleyProgress p : open) {
            if (p.jobId != null && !p.jobId.isEmpty()) continue;
            Map<String, Object> m = snapshot(p);
            if (m.isEmpty()) continue;
            m.put("key", "work-" + p.id);
            out.add(m);
        }
        out.addAll(HaleyModelVault.going(c));
        if (LocalChat.warming) out.add(new HashMap<>(Map.of("key", "warming", "title", "Getting her model ready", "text", "",
                "done", 0, "total", 0, "seconds", 0)));
        return out;
    }

    /** Stops one of {@link #others}, where that is possible. */
    public static void stopOther(Context c, String key) {
        if (key != null && key.startsWith("download-")) {
            HaleyModelVault.Item i = HaleyModelVault.item(key.substring("download-".length()));
            if (i != null) HaleyModelVault.cancel(c, i);
        }
    }

    private static Map<String, Object> snapshot(HaleyProgress p) {
        Map<String, Object> m = new HashMap<>();
        if (p == null || !p.open) return m;
        Sample s = p.sample;
        m.put("title", p.title); m.put("text", s.text()); m.put("done", s.done()); m.put("total", s.total());
        m.put("seconds", (int) ((android.os.SystemClock.elapsedRealtime() - p.began) / 1000));
        return m;
    }
}
