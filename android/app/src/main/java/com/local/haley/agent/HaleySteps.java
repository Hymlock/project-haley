package com.local.haley.agent;

import android.Manifest;
import android.content.Context;
import android.content.SharedPreferences;
import android.hardware.Sensor;
import android.hardware.SensorEvent;
import android.hardware.SensorEventListener;
import android.hardware.SensorManager;
import android.location.Location;
import android.location.LocationListener;
import android.location.LocationManager;
import android.os.Handler;
import android.os.HandlerThread;
import android.os.SystemClock;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;

/**
 * Haley's own step count: the phone's counter, less what {@link HaleyStepJudge} says was not walked.
 * The sensor chip collects the steps and hands them over in batches, so the phone can sleep. Steps
 * from a time when Haley was not running cannot be judged and are taken as the phone counted them.
 */
final class HaleySteps {
    private HaleySteps() {}

    private static final int BATCH_US = 120_000_000;
    private static final long ASK_MS = 240_000;

    // Detector events are in monotonic nanos for exact raw-snapshot ownership;
    // the cadence and location judgement still work in milliseconds.
    private static final List<Long> detectorNanos = new ArrayList<>();
    private static final List<Long> rides = new ArrayList<>(), walks = new ArrayList<>();
    private static SensorEventListener ear, counter;
    private static volatile long enabledAt;
    private static volatile boolean wasRecording;
    // Accessed under detectorNanos, like raw/total. The extra in-process fence also works
    // on devices which don't expose a boot counter.
    private static long lastRawAt;
    private static boolean baselineUnsettled;
    private static final String BASELINED = "recordingBaselineV2";
    private record Raw(double value, long at) {}
    private static LocationListener place;
    private static HandlerThread thread;
    private static Handler work;
    private static Location before;
    private static long asked = -ASK_MS;
    private static volatile CountDownLatch flushed;

    private static SharedPreferences kept(Context c) {
        return c.getApplicationContext().getSharedPreferences("haley_steps", Context.MODE_PRIVATE);
    }

    /** Listens while steps are recorded, and stops when they are not. Safe to call at any time. */
    static synchronized void refresh(Context context) {
        Context c = context.getApplicationContext();
        SensorManager sm = c.getSystemService(SensorManager.class);
        LocationManager places = c.getSystemService(LocationManager.class);
        boolean want = sm != null && recording(c);
        if (!want) {
            if (ear != null && sm != null) sm.unregisterListener(ear);
            if (counter != null && sm != null) sm.unregisterListener(counter);
            counter = null;
            if (place != null && places != null) places.removeUpdates(place);
            if (thread != null) thread.quitSafely();
            ear = null;
            place = null;
            thread = null;
            synchronized (detectorNanos) {
                detectorNanos.clear(); rides.clear(); walks.clear();
                before = null;
                wasRecording = false;
                enabledAt = SystemClock.elapsedRealtimeNanos();
                lastRawAt = 0;
                // The chip may keep counting for other apps while Haley is off.
                if (sm != null) kept(c).edit().remove("raw").remove("rawBoot").remove("rawAt").apply();
            }
            return;
        }
        if (!wasRecording) {
            enabledAt = SystemClock.elapsedRealtimeNanos();
            wasRecording = true;
        }
        if (thread == null) {
            thread = new HandlerThread("haley-steps");
            thread.start();
            work = new Handler(thread.getLooper());
        }
        if (counter == null) {
            Sensor s = sm.getDefaultSensor(Sensor.TYPE_STEP_COUNTER);
            if (s != null) {
                SensorEventListener chip = new SensorEventListener() {
                    @Override public void onSensorChanged(SensorEvent e) {
                        // Keep the chip active while opt-in remains on, even without a
                        // Steps screen. Only claim an initial baseline in this callback.
                        if (e.values.length == 0) return;
                        synchronized (detectorNanos) { prepare(c, new Raw(e.values[0], e.timestamp)); }
                    }
                    @Override public void onAccuracyChanged(Sensor s, int a) { }
                };
                if (register(sm, chip, s, 0)) counter = chip;
            }
        }
        if (ear == null) {
            Sensor s = sm.getDefaultSensor(Sensor.TYPE_STEP_DETECTOR, true);
            if (s == null) s = sm.getDefaultSensor(Sensor.TYPE_STEP_DETECTOR);
            if (s != null) {
                Ear mine = new Ear(c);
                if (register(sm, mine, s, BATCH_US)) ear = mine;
            }
            if (ear == null && counter == null) {
                thread.quitSafely();
                thread = null;
                return;
            }
        }
        if (place == null && places != null && HaleySensorStreams.granted(c, Manifest.permission.ACCESS_FINE_LOCATION)) {
            // Only listens along when another app, such as the map, asks where the phone is.
            LocationListener along = new LocationListener() {
                @Override public void onLocationChanged(Location l) { moved(l); }
                @Override public void onProviderEnabled(String p) { }
                @Override public void onProviderDisabled(String p) { }
                @Override public void onStatusChanged(String p, int s, android.os.Bundle b) { }
            };
            try {
                places.requestLocationUpdates(LocationManager.PASSIVE_PROVIDER, 10_000, 0, along, thread.getLooper());
                place = along;
            } catch (SecurityException | IllegalArgumentException no) { /* the rhythm alone decides */ }
        }
    }

    private static boolean register(SensorManager sm, SensorEventListener listener, Sensor sensor, int latency) {
        try {
            return sm.registerListener(listener, sensor, SensorManager.SENSOR_DELAY_NORMAL, latency, work);
        } catch (SecurityException revoked) {
            return false;
        }
    }

    private static final class Ear implements SensorEventListener, android.hardware.SensorEventListener2 {
        private final Context c;
        Ear(Context c) { this.c = c; }

        @Override public void onSensorChanged(SensorEvent e) {
            long at = e.timestamp / 1_000_000L;
            int fresh;
            synchronized (detectorNanos) {
                if (!wasRecording || e.timestamp < enabledAt ||
                        !HaleySensorLive.accepts("steps_total", e.timestamp)) return;
                detectorNanos.add(e.timestamp);
                fresh = detectorNanos.size();
            }
            long now = SystemClock.elapsedRealtime();
            // The map is closed: one look at the speed while steps come in, only where places are recorded.
            if (fresh >= HaleyStepJudge.FEWEST && now - at < 30_000 && now - asked > ASK_MS && HaleySensorRecord.on(c, "precise_location")) {
                asked = now;
                new Thread(() -> moved(HaleySensorStreams.currentFix(c)), "haley-steps-speed").start();
            }
        }
        @Override public void onFlushCompleted(Sensor s) {
            CountDownLatch l = flushed;
            if (l != null) l.countDown();
        }
        @Override public void onAccuracyChanged(Sensor s, int a) { }
    }

    private static void moved(Location l) {
        if (l == null) return;
        synchronized (detectorNanos) {
            long at = l.getElapsedRealtimeNanos() / 1_000_000L;
            double speed = -1;
            if (l.hasSpeed()) speed = l.getSpeed();
            else if (before != null) {
                double gap = (l.getElapsedRealtimeNanos() - before.getElapsedRealtimeNanos()) / 1e9;
                float off = l.getAccuracy() + before.getAccuracy(), way = l.distanceTo(before);
                if (gap >= 5 && gap <= 300) speed = Math.max(0, way - off) / gap;
            }
            before = l;
            if (speed < 0) return;
            (speed >= HaleyStepJudge.RIDE ? rides : walks).add(at);
        }
    }

    private static final Object sampleGate = new Object();
    private static final String LIVE_ORIGIN = "liveOrigin";
    private static final String LIVE_ORIGIN_PENDING = "liveOriginPending";
    private static Double liveOrigin;
    private static final HaleyStepDisplayCounter display = new HaleyStepDisplayCounter();
    private static Integer boot;

    /** Serialize native reads with resets, so an older sampled total cannot settle after reset. */
    static Double sample(Context c) {
        synchronized (sampleGate) {
            Raw raw = read(c);
            return raw == null ? null : settle(c, raw);
        }
    }

    private static Raw read(Context c) {
        HaleySensorFacts.Observed s = HaleySensorFacts.observe(c, Sensor.TYPE_STEP_COUNTER, "steps_total");
        return s != null && s.values().length > 0 ? new Raw(s.values()[0], s.at()) : null;
    }

    private static boolean recording(Context c) {
        return HaleySensorRecord.live(c).contains("steps_total")
                && (android.os.Build.VERSION.SDK_INT < 29
                    || HaleySensorStreams.granted(c, Manifest.permission.ACTIVITY_RECOGNITION));
    }

    // Under detectorNanos. Live, background, and the recording listener share one first baseline;
    // compare observation times, not the order in which one-shot reads finish.
    private static boolean prepare(Context c, Raw observation) {
        double raw = observation.value();
        long at = observation.at();
        if (!Double.isFinite(raw) || raw < 0 || at > SystemClock.elapsedRealtimeNanos()
                || !HaleySensorLive.accepts("steps_total", at) || !recording(c)) return false;
        SharedPreferences k = kept(c);
        int currentBoot = boot(c);
        long sameBootAt = currentBoot > 0 && k.getInt("rawBoot", -1) == currentBoot
                ? k.getLong("rawAt", 0) : 0;
        if (!HaleyStepDisplayCounter.currentRaw(at, enabledAt, Math.max(lastRawAt, sameBootAt))) return false;
        boolean known = k.getBoolean(BASELINED, false);
        double total = Double.parseDouble(k.getString("total", "-1"));
        boolean repairOrigin = HaleyStepDisplayCounter.needsStoredOrigin(known,
                k.getAll().get(LIVE_ORIGIN), k.getBoolean(LIVE_ORIGIN_PENDING, false));
        if (known && k.contains("raw") && total >= 0 && !baselineUnsettled && !repairOrigin) return true;
        SharedPreferences.Editor baseline = k.edit().putBoolean(BASELINED, true)
                .putString("raw", String.valueOf(raw)).putInt("rawBoot", currentBoot)
                .putLong("rawAt", at).putString("total", String.valueOf(Math.max(0, total)));
        // An unbased pre-update display may contain the chip's boot total. Start
        // that display at the recorded baseline, without modifying saved history,
        // a user-established display origin, or a pending reset.
        if (repairOrigin) baseline.putString(LIVE_ORIGIN, String.valueOf(Math.max(0, total)));
        // Failed SharedPreferences.commit can still change its RAM view. Do
        // not use that view as a hardware baseline until a commit succeeds.
        boolean retry = baselineUnsettled;
        baselineUnsettled = !baseline.commit();
        if (baselineUnsettled) return false;
        lastRawAt = at;
        if (repairOrigin || retry) {
            liveOrigin = null;
            loadOrigin(c);
            if (!display.waitingForOrigin()) display.reset(at);
        }
        detectorNanos.removeIf(t -> t <= at);
        return true;
    }

    /** Starts a new live count only; the historical accumulator and its rows never reset here. */
    static boolean resetLive(Context c) { return resetLive(c, null); }

    // Only the filtered, settled total can anchor history. The live display may
    // include unclassified movement until the next detector batch is settled.
    static boolean resetLive(Context c, HaleySensorStore history) {
        synchronized (sampleGate) {
            if (!canReset(c)) return false;
            Raw raw = read(c);
            Double origin = raw == null ? null : settle(c, raw);
            if (!canReset(c)) return false;
            long sampled = SystemClock.elapsedRealtimeNanos();
            if (origin == null) {
                // A stationary on-change step sensor may be silent for much
                // longer than the one-shot read. Persist the reset, not the
                // old total. The first genuinely new event establishes zero.
                synchronized (detectorNanos) {
                    if (!canReset(c)) return false;
                    loadOrigin(c);
                    display.awaitOrigin(sampled);
                    return kept(c).edit().putBoolean(LIVE_ORIGIN_PENDING, true).commit();
                }
            }
            // The pre-reset batch was settled so later filtering cannot subtract
            // its steps from the new session.
            synchronized (detectorNanos) {
                if (!canReset(c)) return false;
                loadOrigin(c);
                if (!kept(c).edit().putString(LIVE_ORIGIN, String.valueOf(origin))
                        .remove(LIVE_ORIGIN_PENDING).commit()) {
                    display.awaitOrigin(sampled);
                    return false;
                }
                if (history != null) HaleySensorRecord.isolatedStepHistory(history, origin);
                liveOrigin = origin;
                display.reset(sampled);
                return true;
            }
        }
    }

    // A paused recorder with no raw baseline will settle its first reading at the
    // saved filtered total. That total is already an exact origin, without a chip read.
    static Double pausedOrigin(Context c) {
        synchronized (sampleGate) {
            SharedPreferences k = kept(c);
            if (k.contains("raw") || !k.contains("total")) return null;
            return Double.valueOf(k.getString("total", "-1"));
        }
    }

    static boolean canReset(Context c) {
        android.app.KeyguardManager guard = c.getSystemService(android.app.KeyguardManager.class);
        return HaleySensorRecord.sensorMutationUnlocked(guard) && recording(c);
    }

    private static int boot(Context c) {
        if (boot == null) boot = HaleySensorRecord.bootCount(c);
        return boot;
    }

    private static void loadOrigin(Context c) {
        if (liveOrigin != null) return;
        SharedPreferences p = kept(c);
        Double origin = HaleyStepDisplayCounter.storedOrigin(p.getAll().get(LIVE_ORIGIN));
        liveOrigin = origin == null ? 0.0 : origin;
        if (p.getBoolean(LIVE_ORIGIN_PENDING, false)) display.awaitOrigin(0L);
    }

    /** At each round of the record: what came in since the last one is judged and added. */
    private static Double settle(Context context, Raw observation) {
        Context c = context.getApplicationContext();
        double raw = observation.value();
        SensorEventListener now;
        synchronized (HaleySteps.class) { now = ear; }
        if (now != null) {
            CountDownLatch l = flushed = new CountDownLatch(1);
            SensorManager sm = c.getSystemService(SensorManager.class);
            try {
                if (sm != null && sm.flush(now)) l.await(1_500, TimeUnit.MILLISECONDS);
            } catch (InterruptedException stop) {
                Thread.currentThread().interrupt();
            }
            flushed = null;
        }
        synchronized (detectorNanos) {
            if (!prepare(c, observation)) return null;
            SharedPreferences k = kept(c);
            double had = Double.parseDouble(k.getString("raw", "-1"));
            double total = Double.parseDouble(k.getString("total", "-1"));
            int currentBoot = boot(c);
            int storedBoot = k.getInt("rawBoot", 0);
            long persistedAt = currentBoot > 0 && storedBoot == currentBoot ? k.getLong("rawAt", 0) : 0;
            double more = had >= 0 ? HaleyStepDisplayCounter.delta(raw, had, currentBoot, storedBoot) : 0;
            var batch = HaleyStepJudge.settle(detectorNanos, Math.max(lastRawAt, persistedAt),
                    observation.at(), more, longs(rides), longs(walks));
            total += batch.kept();
            if (more > 0) HaleyDiagnostics.line("steps phone=" + Math.round(more) + " seen=" + batch.seen()
                    + " walked=" + batch.walked() + " rides=" + rides.size() + " kept=" + Math.round(batch.kept()));
            long old = SystemClock.elapsedRealtime() - HaleyStepJudge.AROUND;
            rides.removeIf(t -> t < old);
            walks.removeIf(t -> t < old);
            lastRawAt = observation.at();
            k.edit().putString("raw", String.valueOf(raw)).putInt("rawBoot", currentBoot)
                    .putLong("rawAt", lastRawAt).putString("total", String.valueOf(total)).apply();
            return total;
        }
    }

    /** The live figure between two rounds: her count so far and what the phone has added since. */
    static boolean current(long time) {
        return time >= enabledAt && display.current(time);
    }

    static Double live(Context c, double raw, long time) {
        synchronized (detectorNanos) {
            if (!current(time) || !prepare(c, new Raw(raw, time))) return null;
            loadOrigin(c);
            double total = counted(c, raw);
            if (display.waitingForOrigin() && Double.isFinite(total) && canReset(c)) {
                if (kept(c).edit().putString(LIVE_ORIGIN, String.valueOf(total))
                        .remove(LIVE_ORIGIN_PENDING).commit()) {
                    liveOrigin = total;
                    display.reset(time);
                }
            }
            return display.read(total, liveOrigin, time);
        }
    }

    private static double counted(Context c, double raw) {
        SharedPreferences k = kept(c);
        double had = Double.parseDouble(k.getString("raw", "-1")), total = Double.parseDouble(k.getString("total", "-1"));
        return HaleyStepDisplayCounter.accumulated(raw, had, total, boot(c), k.getInt("rawBoot", 0));
    }

    private static long[] longs(List<Long> l) {
        long[] out = new long[l.size()];
        for (int i = 0; i < out.length; i++) out[i] = l.get(i);
        return out;
    }
}
