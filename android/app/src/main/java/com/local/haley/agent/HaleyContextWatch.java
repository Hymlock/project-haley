package com.local.haley.agent;

import android.Manifest;
import android.app.PendingIntent;
import android.bluetooth.BluetoothDevice;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.SharedPreferences;
import android.content.pm.PackageManager;
import android.hardware.Sensor;
import android.hardware.SensorEvent;
import android.hardware.SensorEventListener;
import android.hardware.SensorManager;
import android.location.Location;
import android.location.LocationManager;
import android.media.AudioManager;
import android.net.Uri;
import android.os.Build;
import android.os.Handler;
import android.os.HandlerThread;
import android.os.SystemClock;

import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.UUID;

/**
 * What is happening around the phone, as starts for the owner's own routines (Stage 5, "Context for
 * routines"): charging, in a pocket, dark, walking or running, at a place the owner named, and a
 * Bluetooth device such as the car. Each kind is watched only while its own switch is on; nothing is
 * kept but whether the phone was last inside a watched place. Events go to StudioTriggerEvents.
 */
public final class HaleyContextWatch {
    private HaleyContextWatch() {}

    public interface Out { void event(Map<String, Object> event); }

    static final float RADIUS_M = 150f;
    private static final String PLACE_ACTION = "com.local.haley.agent.CONTEXT_PLACE";

    // ---- the rules, without Android (tool/HaleyContextWatchTest.java) -------------------------

    /** A yes/no state that counts only after it has held for a while. The first one is not news. */
    static final class Settled {
        private final long holdYes, holdNo;
        Boolean value, want;
        private long since;

        Settled(long holdYes, long holdNo) { this.holdYes = holdYes; this.holdNo = holdNo; }

        void see(boolean now, long at) {
            if (want == null || want != now) { want = now; since = at; }
        }

        /** Whatever was building up does not count. */
        void drop() { want = value; }

        /** The new state when it has just settled, else null. */
        Boolean settle(long at) {
            if (want == null || want.equals(value) || at - since < (want ? holdYes : holdNo)) return null;
            boolean first = value == null;
            value = want;
            return first ? null : value;
        }

        /** Milliseconds until settle is worth asking again, or -1. */
        long due(long at) {
            if (want == null || want.equals(value)) return -1;
            return Math.max(0, (want ? holdYes : holdNo) - (at - since));
        }
    }

    /** Light and proximity: in a pocket, and dark. A covered sensor says nothing about the room. */
    static final class Cover {
        static final float POCKET_LUX = 10f, DARK_LUX = 5f, LIGHT_LUX = 20f;
        final Settled pocket = new Settled(3_000, 1_500), dark = new Settled(30_000, 10_000);
        private boolean near;
        private float lux = Float.NaN;

        void near(boolean now, long at) { near = now; weigh(at); }
        void lux(float now, long at) { lux = now; weigh(at); }

        private void weigh(long at) {
            pocket.see(near && (Float.isNaN(lux) || lux < POCKET_LUX), at);
            if (near || Float.isNaN(lux)) dark.drop();
            else if (lux < DARK_LUX) dark.see(true, at);
            else if (lux > LIGHT_LUX) dark.see(false, at);
            else dark.drop();
        }
    }

    /** Covered but not in a pocket: lying on its face, or held to an ear during a call. */
    static boolean couldBePocket(float[] gravity, boolean inCall) {
        return !inCall && !(gravity != null && gravity.length > 2 && gravity[2] < -8.5f);
    }

    /**
     * A fall, from accelerometer magnitudes: a short free fall (near zero) or a hard hit
     * (past 25 m/s2 away from rest), then about twenty seconds still. Being picked up,
     * tapped or carried again inside the stillness cancels it: a phone dropped on a
     * table and picked up is not a fall. One candidate at a time; after one, the watch
     * must see clear movement before it can speak again.
     */
    static final class Fall {
        static final long STILL_MS = 20_000;
        private long hitAt = -1, stillSince = -1;
        private boolean done;

        /** True at the moment the stillness has lasted long enough. */
        boolean see(double mag, long at) {
            double away = Math.abs(mag - SensorManager.GRAVITY_EARTH);
            if (done) {
                if (away > 3.0) done = false; // carried again: the watch is live once more
                return false;
            }
            if (hitAt < 0) {
                if (Double.isFinite(mag) && mag > SensorManager.GRAVITY_EARTH + 25.0) hitAt = at;
                return false;
            }
            if (at - hitAt > 30_000) { hitAt = -1; stillSince = -1; return false; }
            if (!Double.isFinite(mag) || away > 1.5) {
                if (at - hitAt >= 10_000) hitAt = -1;
                stillSince = -1;
                return false;
            }
            if (stillSince < 0) stillSince = at;
            if (at - stillSince >= STILL_MS) {
                done = true;
                hitAt = -1;
                stillSince = -1;
                return true;
            }
            return false;
        }
    }

    /** Steps into standing still, walking and running, from cadence over the last 12 seconds. */
    static final class Gait {
        static final int STILL = 0, WALKING = 1, RUNNING = 2;
        static final long WINDOW = 12_000, REST = 45_000;
        private final ArrayDeque<Long> steps = new ArrayDeque<>();
        private long bout = -1;
        int state = STILL;

        /** One step: the words for what began, or null. */
        String step(long at) {
            if (steps.isEmpty() || at - steps.peekLast() > 3_000) { steps.clear(); bout = at; }
            steps.addLast(at);
            while (at - steps.peekFirst() > WINDOW) steps.removeFirst();
            if (at - bout < WINDOW) return null;
            int was = state;
            if (steps.size() >= 28) state = RUNNING;
            else if (steps.size() >= 14) state = WALKING;
            if (state == was) return null;
            if (state == RUNNING) return "starts running";
            return was == STILL ? "starts walking" : null; // slowing from a run is not a new walk
        }

        String rest(long at) {
            if (state == STILL || steps.isEmpty() || at - steps.peekLast() < REST) return null;
            state = STILL;
            return "stops";
        }
    }

    /** Attribution to the live registration, not just a reusable place name. */
    static boolean activePlace(String current, Set<String> registered, String incoming, String name) {
        return current != null && current.equals(incoming) && registered.contains(name);
    }

    /** A stale, future or imprecise fix cannot establish an arrival baseline. */
    static Boolean placeBaseline(float distanceM, float accuracyM, long fixNs, long nowNs) {
        if (fixNs <= 0 || fixNs > nowNs || nowNs - fixNs > 60_000_000_000L
                || !Float.isFinite(distanceM) || distanceM < 0
                || !Float.isFinite(accuracyM) || accuracyM < 0 || accuracyM > RADIUS_M) return null;
        if (distanceM + accuracyM <= RADIUS_M) return true;
        if (distanceM - accuracyM > RADIUS_M) return false;
        return null;
    }

    /**
     * Whether a place report is a real arrival or leaving. inside: what was known before (null: not
     * known). Android reports "entering" at once for a place the phone is already in when the watch
     * begins; that is where the phone is, not an arrival.
     */
    static boolean moved(Boolean inside, boolean entering, long sinceWatchedMs) {
        if (inside != null) return inside != entering;
        return !entering || sinceWatchedMs > 60_000;
    }

    interface Acquisition { boolean accepts(String key, long nanos); }
    private static final Acquisition LIVE_FENCE = HaleySensorLive::accepts;

    /**
     * One figure the owner asked to be told about: over or under a level, held for a while. Coming
     * back has to be clear of the level by a twentieth, so a reading hovering at it starts nothing.
     * No reading is not "under": it leaves things as they are. What already holds when the watch
     * begins is not news.
     */
    static final class Level {
        final String id, key;
        private final boolean over;
        private final double at;
        final Settled state;
        final PastThenBack back; // not null: fire on coming back after long enough past
        double last = Double.NaN;
        private long acquired = -1;
        Boolean backNews;
        String gateKey = ""; // another stream that must read 1 for this to count (charging)
        private boolean gate;
        private long gateAt = -1;

        Level(String id, String key, boolean over, double at, long holdMs) {
            this(id, key, over, at, holdMs, 0);
        }

        Level(String id, String key, boolean over, double at, long holdMs, long pastMs) {
            this.id = id; this.key = key; this.over = over; this.at = at;
            this.state = new Settled(holdMs, 0);
            this.back = pastMs > 0 ? new PastThenBack(pastMs) : null;
        }

        // Require the predicate and value from the same acquisition. Never
        // let an older predicate update reopen a gate already closed.
        void seeGate(boolean open, long nanos) {
            if (nanos < 0 || nanos < gateAt) return;
            gateAt = nanos;
            gate = open;
            if (!open) {
                acquired = -1;
                last = Double.NaN;
                state.drop();
                backNews = null;
                if (back != null) back.clear();
            }
        }

        /** What was known before Haley was last closed, so passing the level meanwhile is news. */
        void known(Boolean past) { state.value = past; state.want = past; }

        void invalidateReading() {
            acquired = -1;
            last = Double.NaN;
            backNews = null;
            known(null);
            if (back != null) back.clear();
        }

        boolean hasCurrentReading(Acquisition fence) {
            if (acquired < 0) return false;
            if (!fence.accepts(key, acquired) ||
                    (!gateKey.isEmpty() && !fence.accepts(gateKey, acquired))) {
                invalidateReading();
                return false;
            }
            return gateKey.isEmpty() || (gate && gateAt == acquired);
        }

        void observe(double value, long nanos, Acquisition fence) {
            hasCurrentReading(fence);
            if (nanos < 0 || nanos < acquired || !fence.accepts(key, nanos)
                    || !Double.isFinite(value) || (!gateKey.isEmpty() &&
                    (!gate || gateAt != nanos || !fence.accepts(gateKey, nanos)))) return;
            acquired = nanos;
            see(value, nanos / 1_000_000L);
        }

        void see(double v, long now) {
            if (Double.isNaN(v) || Double.isInfinite(v)) return;
            if (!gateKey.isEmpty() && !gate) return;
            last = v;
            double margin = Math.max(Math.abs(at) * 0.05, 1e-6);
            boolean past = over ? v > at : v < at;
            boolean clear = over ? v <= at - margin : v >= at + margin;
            if (back != null) {
                backNews = back.see(past, now) ? Boolean.TRUE : backNews;
                return;
            }
            if (past) state.see(true, now);
            else if (clear || !Boolean.TRUE.equals(state.value)) state.see(false, now);
        }
    }

    /**
     * Past a level for at least a while, then back (the washer: shaking steadily
     * for several minutes, then still). Fires once, when it comes back; a short
     * burst never arms it, and movement again after arming starts over.
     */
    static final class PastThenBack {
        private final long needMs;
        private long pastSince = -1, backSince = -1;
        private boolean armed;

        PastThenBack(long needMs) { this.needMs = needMs; }

        void clear() {
            armed = false;
            pastSince = backSince = -1;
        }

        /** True at the moment it comes back after enough time past. */
        boolean see(boolean past, long now) {
            if (past) {
                backSince = -1;
                if (pastSince < 0) pastSince = now;
                if (now - pastSince >= needMs) armed = true;
                return false;
            }
            if (!armed) { pastSince = -1; return false; }
            if (backSince < 0) backSince = now;
            if (now - backSince >= 10_000) {
                // Retire the completed cycle; a new sustained bout can arm
                // this same saved alert without repeating the quiet cycle.
                clear();
                return true;
            }
            return false;
        }
    }

    // ---- the phone ----------------------------------------------------------------------------

    private static Context app;
    private static Out out;
    private static Set<String> on = new HashSet<>();
    private static HandlerThread thread;
    private static Handler work;
    private static BroadcastReceiver power, bluetooth, placeHeard;
    private static SensorEventListener cover, steps;
    private static final List<PendingIntent> alerts = new ArrayList<>();
    private static String placesNow = "";
    private static long placesSince;
    private static String placeEpoch;
    private static final Map<String, String> placeKeys = new HashMap<>();
    private static Boolean plugged;
    private static volatile List<Level> levels = new ArrayList<>();
    private static volatile SensorEventListener levelHeard;
    private static Runnable levelTick;
    private static List<Map<String, Object>> rules = new ArrayList<>();

    /** The owner's sensor alerts: {id, key, over or under, holdSec}. Watched only with the "sensor" kind on. */
    public static synchronized void rules(List<Map<String, Object>> list) { rules = new ArrayList<>(list); }

    private static void tellLevels() {
        long now = SystemClock.elapsedRealtime();
        for (Level l : levels) synchronized (l) {
            if (!l.hasCurrentReading(LIVE_FENCE) || !levels.contains(l)) continue;
            Boolean before = l.state.value;
            Boolean news = l.state.settle(now);
            if (!l.hasCurrentReading(LIVE_FENCE)) continue;
            if (l.id.startsWith(HaleySensorAlerts.MINE)) {
                String id = l.id.substring(HaleySensorAlerts.MINE.length());
                if (l.state.value != null && !l.state.value.equals(before)) HaleySensorAlerts.is(app, id, l.state.value);
                if (Boolean.TRUE.equals(news) || Boolean.TRUE.equals(l.backNews)) {
                    l.backNews = null;
                    if (l.hasCurrentReading(LIVE_FENCE)) HaleySensorAlerts.fired(app, id, l.last);
                }
                continue;
            }
            if (Boolean.TRUE.equals(news)) {
                Map<String, Object> e = new HashMap<>();
                e.put("kind", "sensor");
                e.put("when", l.id);
                e.put("name", l.key);
                e.put("value", l.last);
                Out to = out;
                if (to != null && on.contains("sensor") && l.hasCurrentReading(LIVE_FENCE)) to.event(e);
            }
        }
    }

    /** Clear only the affected derived state, not the configured alert or another sensor. */
    static void resetReading(Context context, String key) {
        for (Level l : levels) synchronized (l) {
            if (l.key.equals(key) || l.gateKey.equals(key)) {
                l.invalidateReading();
                if (l.gateKey.equals(key)) l.seeGate(false, HaleySensorLive.observationTime());
            }
        }
        HaleySensorAlerts.resetBaseline(context, key);
    }

    // A saved event has no falling sample. A level watcher could miss it between ticks.
    static void soundEvent(Context c, String key, java.util.function.BooleanSupplier still) {
        if (!still.getAsBoolean()) return;
        for (Map<String,Object> a : HaleySensorAlerts.list(c)) {
            if (key.equals(a.get("key")) && a.get("over") instanceof Number n && n.doubleValue() < 1
                    && still.getAsBoolean()) HaleySensorAlerts.fired(c, String.valueOf(a.get("id")), 1);
        }
        Handler h = work;
        if (h != null) h.post(() -> {
            if (!still.getAsBoolean()) return;
            for (Level l : levels) {
                if (!key.equals(l.key) || l.id.startsWith(HaleySensorAlerts.MINE) || !l.over || l.at >= 1) continue;
                Map<String,Object> e = new HashMap<>();
                e.put("kind", "sensor");
                e.put("when", l.id);
                e.put("name", key);
                e.put("value", 1.0);
                Out to = out;
                if (to != null && on.contains("sensor")) to.event(e);
            }
        });
    }

    static void level(String key, double value, long acquired) {
        if (!HaleySensorLive.accepts(key, acquired) || !Double.isFinite(value)) return;
        for (Level l : levels) synchronized (l) {
            if (l.key.equals(key)) l.observe(value, acquired, LIVE_FENCE);
            if (l.gateKey.equals(key) && HaleySensorLive.accepts(key, acquired)) l.seeGate(value >= 0.5, acquired);
        }
    }

    static void round(Context c, Map<String, Object> row) {
        round(c, row, HaleySensorLive.observationTime());
    }

    /** A recording round's readings, for what is not watched as it happens (radios, speed, storage). */
    static void round(Context c, Map<String, Object> row, long requestedAt) {
        if (levels.isEmpty()) alerts(c);
        if (levels.isEmpty()) return;
        // With the record off, or this stream's switch off, an alert still needs its own look.
        for (Level l : levels) {
            int type = HaleySensorLive.typeOf(l.key);
            if (row.containsKey(l.key) || type < 0 || type == Sensor.TYPE_STEP_COUNTER) continue;
            final long requested = HaleySensorLive.observationTime();
            float[] v = HaleySensorFacts.read(app, type);
            if (v != null) level(l.key, figure(type, v, 5f), requested);
        }
        batteryLevels();
        for (Map.Entry<String, Object> e : row.entrySet()) {
            if (e.getValue() instanceof Number) level(e.getKey(), ((Number) e.getValue()).doubleValue(), requestedAt);
        }
        tellLevels();
    }

    /** The catalog's figure for a raw event. */
    private static double figure(int type, float[] v, float range) {
        if (type == Sensor.TYPE_PROXIMITY) return v[0] < Math.min(5f, range) ? 1 : 0;
        double d = HaleySensorLive.figures(type, v)[0];
        // The record's movement is how far from lying still; the raw figure holds gravity too.
        return type == Sensor.TYPE_ACCELEROMETER ? Math.abs(d - SensorManager.GRAVITY_EARTH) : d;
    }

    /** The owner's own sensor alerts (HaleySensorAlerts), whatever the routine switches say. */
    static synchronized void alerts(Context c) {
        app = c.getApplicationContext();
        boolean routines = on.contains("sensor");
        if (!fallOn()) { falling(false); fallOk(null); }
        if (!routines && levels.isEmpty() && !HaleySensorAlerts.any(app) && !fallOn()) return;
        if (thread == null) {
            thread = new HandlerThread("haley-context");
            thread.start();
            work = new Handler(thread.getLooper());
        }
        falling(fallOn());
        levels(routines);
    }

    private static boolean batteryLevels() {
        boolean battery = false;
        for (Level l : levels) if (l.key.startsWith("battery_") || l.key.equals("thermal_status") || l.key.equals("charging")) battery = true;
        if (!battery) return false;
        final long requested = HaleySensorLive.observationTime();
        Map<String, Object> b = HaleyChargingTelemetry.read(app);
        Object charge = b.get("isCharging");
        Object percent = b.get("batteryLevel");
        if (charge instanceof Boolean) level("charging", (Boolean) charge ? 1 : 0, requested);
        if (!(charge instanceof Boolean) || !(percent instanceof Number)
                || !Double.isFinite(((Number) percent).doubleValue())) {
            // An unknown predicate must close this private rule, but must not
            // be published as a real unplug event to independent watches.
            for (Level l : levels) synchronized (l) {
                if (l.gateKey.equals("charging") && (!(charge instanceof Boolean) || l.key.equals("battery_pct"))) {
                    l.seeGate(false, requested);
                }
            }
        }
        if (percent instanceof Number) level("battery_pct", ((Number) percent).doubleValue(), requested);
        if (b.get("temperatureC") instanceof Number) level("battery_c", ((Number) b.get("temperatureC")).doubleValue(), requested);
        if (b.get("currentMa") instanceof Number) level("battery_ma", ((Number) b.get("currentMa")).doubleValue(), requested);

        Double w = HaleySensorStreams.watts(b);
        if (w != null) level("battery_w", w, requested);
        android.os.PowerManager p = app.getSystemService(android.os.PowerManager.class);
        if (p != null && Build.VERSION.SDK_INT >= 29) level("thermal_status", p.getCurrentThermalStatus(), requested);
        return true;
    }

    /** Sensors are listened to slowly; battery and heat are looked at once a minute. */
    private static boolean levels(boolean want) {
        SensorManager sm = app.getSystemService(SensorManager.class);
        if (levelHeard != null && sm != null) sm.unregisterListener(levelHeard);
        if (levelTick != null && work != null) work.removeCallbacks(levelTick);
        levelHeard = null;
        levelTick = null;
        List<Level> now = new ArrayList<>();
        if (want) {
            for (Map<String, Object> r : rules) {
                Object id = r.get("id"), key = r.get("key"), over = r.get("over"), under = r.get("under"), hold = r.get("holdSec");
                Object at = over instanceof Number ? over : under;
                if (!(id instanceof String) || !(key instanceof String) || !(at instanceof Number)) continue;
                now.add(new Level((String) id, (String) key, over instanceof Number, ((Number) at).doubleValue(),
                        hold instanceof Number ? Math.max(0, ((Number) hold).longValue()) * 1000 : 0));
            }
        }
        for (Map<String, Object> r : HaleySensorAlerts.list(app)) {
            if (Boolean.FALSE.equals(r.get("on"))) continue;
            Object hold = r.get("holdSec"), over = r.get("over"), pastMin = r.get("pastMin"), gate = r.get("gate");
            String id = String.valueOf(r.get("id"));
            Level l = new Level(HaleySensorAlerts.MINE + id, String.valueOf(r.get("key")), over instanceof Number,
                    ((Number) (over instanceof Number ? over : r.get("under"))).doubleValue(),
                    hold instanceof Number ? Math.max(0, ((Number) hold).longValue()) * 1000 : 0,
                    pastMin instanceof Number ? Math.max(0, ((Number) pastMin).longValue()) * 60_000 : 0);
            if (gate instanceof String) l.gateKey = (String) gate;
            l.known(HaleySensorAlerts.was(app, id));
            now.add(l);
        }
        levels = now;
        if (now.isEmpty()) return true;
        final SensorEventListener heard = new SensorEventListener() {
            @Override public void onSensorChanged(SensorEvent e) {
                if (levelHeard != this || e.timestamp > HaleySensorLive.observationTime()) return;
                int type = e.sensor.getType();
                double v = figure(type, e.values, e.sensor.getMaximumRange());
                for (Level l : levels) if (HaleySensorLive.typeOf(l.key) == type) synchronized (l) {
                    if (levelHeard != this) return;
                    l.observe(v, e.timestamp, LIVE_FENCE);
                }
                tellLevels();
            }
            @Override public void onAccuracyChanged(Sensor s, int a) { }
        };
        levelHeard = heard;
        Set<Integer> types = new HashSet<>();
        for (Level l : now) {
            int type = HaleySensorLive.typeOf(l.key);
            Sensor s = type < 0 || sm == null || !types.add(type) ? null : sm.getDefaultSensor(type);
            if (s != null && type != Sensor.TYPE_STEP_COUNTER) sm.registerListener(heard, s, SensorManager.SENSOR_DELAY_NORMAL, work);
        }
        levelTick = new Runnable() {
            @Override public void run() {
                if (levelTick != this) return;
                boolean battery = batteryLevels();
                tellLevels(); // a level held long enough counts without a new reading
                work.postDelayed(this, battery ? 60_000 : 5_000);
            }
        };
        work.post(levelTick);
        return true;
    }

    /** Watches exactly [kinds]; [places] are {name, lat, lon}. Returns what Android lets it watch. */
    public static synchronized Map<String, Object> set(Context context, Set<String> kinds,
                                                       List<Map<String, Object>> places, Out to) {
        app = context.getApplicationContext();
        out = to;
        on = new HashSet<>(kinds);
        if (thread == null && (on.contains("pocket") || on.contains("dark") || on.contains("walking") || on.contains("sensor"))) {
            thread = new HandlerThread("haley-context");
            thread.start();
            work = new Handler(thread.getLooper());
        }
        Map<String, Object> can = new HashMap<>();
        charging(on.contains("charging"));
        can.put("charging", true);
        boolean covered = cover(on.contains("pocket") || on.contains("dark"));
        can.put("pocket", covered && has(Sensor.TYPE_PROXIMITY));
        can.put("dark", covered && has(Sensor.TYPE_LIGHT));
        can.put("walking", walking(on.contains("walking")));
        can.put("bluetooth", bluetooth(on.contains("bluetooth")));
        can.put("sensor", levels(on.contains("sensor")));
        can.put("place", places(on.contains("place") ? places : new ArrayList<>()));
        return can;
    }

    private static boolean granted(String permission, int from) {
        return Build.VERSION.SDK_INT < from || app.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED;
    }

    private static boolean has(int type) {
        SensorManager sm = app.getSystemService(SensorManager.class);
        return sm != null && sm.getDefaultSensor(type) != null;
    }

    private static void say(String kind, String when, String name) {
        Map<String, Object> e = new HashMap<>();
        e.put("kind", kind);
        e.put("when", when);
        e.put("name", name == null ? "" : name);
        Out to = out;
        if (to != null && on.contains(kind)) to.event(e);
    }

    private static void listen(BroadcastReceiver r, IntentFilter f, boolean fromOtherSystemApps) {
        // Bluetooth is part of Android but not the system user, so its (protected) broadcasts need
        // an exported receiver.
        if (Build.VERSION.SDK_INT >= 33) {
            app.registerReceiver(r, f, fromOtherSystemApps ? Context.RECEIVER_EXPORTED : Context.RECEIVER_NOT_EXPORTED);
        } else {
            app.registerReceiver(r, f);
        }
    }

    private static void unlisten(BroadcastReceiver r) {
        try { app.unregisterReceiver(r); } catch (IllegalArgumentException ignored) { }
    }

    private static void charging(boolean want) {
        if (want && power == null) {
            android.os.BatteryManager b = app.getSystemService(android.os.BatteryManager.class);
            plugged = b == null ? null : b.isCharging();
            power = new BroadcastReceiver() {
                @Override public void onReceive(Context c, Intent i) {
                    boolean now = Intent.ACTION_POWER_CONNECTED.equals(i.getAction());
                    if (plugged != null && plugged == now) return;
                    plugged = now;
                    say("charging", now ? "plugged in" : "unplugged", null);
                }
            };
            IntentFilter f = new IntentFilter(Intent.ACTION_POWER_CONNECTED);
            f.addAction(Intent.ACTION_POWER_DISCONNECTED);
            listen(power, f, false);
        } else if (!want && power != null) {
            unlisten(power);
            power = null;
        }
    }

    private static boolean bluetooth(boolean want) {
        boolean may = granted(Manifest.permission.BLUETOOTH_CONNECT, 31);
        if (want && may && bluetooth == null) {
            bluetooth = new BroadcastReceiver() {
                @Override @SuppressWarnings("deprecation") public void onReceive(Context c, Intent i) {
                    BluetoothDevice d = i.getParcelableExtra(BluetoothDevice.EXTRA_DEVICE);
                    String name = null;
                    try { if (d != null) name = d.getName(); } catch (SecurityException off) { return; }
                    say("bluetooth", BluetoothDevice.ACTION_ACL_CONNECTED.equals(i.getAction()) ? "connects" : "disconnects", name);
                }
            };
            IntentFilter f = new IntentFilter(BluetoothDevice.ACTION_ACL_CONNECTED);
            f.addAction(BluetoothDevice.ACTION_ACL_DISCONNECTED);
            listen(bluetooth, f, true);
        } else if ((!want || !may) && bluetooth != null) {
            unlisten(bluetooth);
            bluetooth = null;
        }
        return may;
    }

    private static boolean cover(boolean want) {
        SensorManager sm = app.getSystemService(SensorManager.class);
        if (sm == null) return false;
        if (!want) {
            if (cover != null) sm.unregisterListener(cover);
            cover = null;
            return true;
        }
        if (cover != null) return true;
        final Cover rules = new Cover();
        final SensorEventListener[] self = new SensorEventListener[1];
        final Runnable[] check = new Runnable[1];
        check[0] = () -> {
            if (cover != self[0]) return;
            long now = SystemClock.elapsedRealtime();
            if (rules.pocket.due(now) == 0 && Boolean.TRUE.equals(rules.pocket.want) && rules.pocket.value != null) {
                AudioManager audio = app.getSystemService(AudioManager.class);
                boolean call = audio != null && audio.getMode() != AudioManager.MODE_NORMAL;
                // Not a pocket: forgotten until the sensor is uncovered and covered again.
                if (!couldBePocket(HaleySensorFacts.read(app, Sensor.TYPE_ACCELEROMETER), call)) rules.pocket.drop();
            }
            Boolean pocket = rules.pocket.settle(now), dark = rules.dark.settle(now);
            if (pocket != null) say("pocket", pocket ? "goes in" : "comes out", null);
            if (dark != null) say("dark", dark ? "gets dark" : "gets light", null);
            long a = rules.pocket.due(now), b = rules.dark.due(now);
            long next = a < 0 ? b : b < 0 ? a : Math.min(a, b);
            if (next >= 0) work.postDelayed(check[0], Math.max(next, 100));
        };
        self[0] = new SensorEventListener() {
            @Override public void onSensorChanged(SensorEvent e) {
                long now = SystemClock.elapsedRealtime();
                if (e.sensor.getType() == Sensor.TYPE_PROXIMITY) {
                    rules.near(e.values[0] < Math.min(5f, e.sensor.getMaximumRange()), now);
                } else {
                    rules.lux(e.values[0], now);
                }
                work.removeCallbacks(check[0]);
                work.post(check[0]);
            }
            @Override public void onAccuracyChanged(Sensor s, int a) { }
        };
        cover = self[0];
        for (int type : new int[]{Sensor.TYPE_PROXIMITY, Sensor.TYPE_LIGHT}) {
            Sensor s = sm.getDefaultSensor(type);
            if (s != null) sm.registerListener(cover, s, SensorManager.SENSOR_DELAY_NORMAL, work);
        }
        return true;
    }

    private static boolean walking(boolean want) {
        SensorManager sm = app.getSystemService(SensorManager.class);
        Sensor s = sm == null ? null : sm.getDefaultSensor(Sensor.TYPE_STEP_DETECTOR);
        boolean may = s != null && granted(Manifest.permission.ACTIVITY_RECOGNITION, 29);
        if (steps != null && (!want || !may)) {
            sm.unregisterListener(steps);
            steps = null;
        }
        if (!want || !may || steps != null) return may;
        final Gait gait = new Gait();
        final SensorEventListener[] self = new SensorEventListener[1];
        final Runnable[] rest = new Runnable[1];
        rest[0] = () -> {
            if (steps != self[0]) return;
            String stopped = gait.rest(SystemClock.elapsedRealtime());
            if (stopped != null) say("walking", stopped, null);
        };
        self[0] = new SensorEventListener() {
            @Override public void onSensorChanged(SensorEvent e) {
                String began = gait.step(e.timestamp / 1_000_000L);
                if (began != null) say("walking", began, null);
                work.removeCallbacks(rest[0]);
                if (gait.state != Gait.STILL) work.postDelayed(rest[0], Gait.REST + 500);
            }
            @Override public void onAccuracyChanged(Sensor sensor, int a) { }
        };
        steps = self[0];
        sm.registerListener(steps, s, SensorManager.SENSOR_DELAY_NORMAL, work);
        return true;
    }

    // ---- the fall check (the owner's own switch, in this watch's process) -----------------------

    private static SensorEventListener fallEar;
    private static final HaleyFallCheck check = new HaleyFallCheck();
    private static Runnable fallSend;
    private static SharedPreferences fallPrefs() {
        return app.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE);
    }

    static boolean fallOn() {
        return app != null && fallPrefs().getBoolean("flutter.haley_sensor_fall", false);
    }

    static synchronized boolean fallReady(Context c) {
        return fallOn() && fallEar != null && HaleyBackgroundWakeService.listening()
            && !recipient("contact").isBlank() && !recipient("number").isBlank()
            && c.checkSelfPermission(android.Manifest.permission.SEND_SMS) == android.content.pm.PackageManager.PERMISSION_GRANTED
            && c.checkSelfPermission(android.Manifest.permission.READ_CONTACTS) == android.content.pm.PackageManager.PERMISSION_GRANTED;
    }

    private static String recipient(String suffix) {
        return fallPrefs().getString("flutter.haley_sensor_fall_" + suffix, "");
    }

    static synchronized String configureFall(Context c, boolean enable, String name, String number) {
        app = c.getApplicationContext();
        fallOk(null);
        falling(false);
        String reason = enable ? HaleySensorAlerts.blocked(app,name,number) : null;
        SharedPreferences.Editor edit = fallPrefs().edit();
        if (enable && reason == null) {
            edit.putString("flutter.haley_sensor_fall_contact",name);
            edit.putString("flutter.haley_sensor_fall_number",number);
        }
        if (!edit.putBoolean("flutter.haley_sensor_fall",enable && reason == null).commit())
            return "I could not save the fall check setting.";
        if (!enable || reason != null) return reason;
        c.getSharedPreferences("haley_sensor_alerts",0).edit().remove("fallFailure").apply();
        alerts(app);
        if (fallEar == null) {
            fallPrefs().edit().putBoolean("flutter.haley_sensor_fall",false).apply();
            return "Fall check is off. The movement sensor is unavailable.";
        }
        return null;
    }

    /** A fall check is asking or counting down to its text. */
    static synchronized boolean fallPending() { return check.pending(); }

    static synchronized boolean fallOk(String token) {
        if (!check.cancel(token)) return false;
        if (fallSend != null && work != null) work.removeCallbacks(fallSend);
        fallSend = null;
        HaleySensorAlerts.fallSettled(app);
        return true;
    }

    private static synchronized void fallBegin() {
        if (!fallOn() || check.pending() || !HaleyBackgroundWakeService.listening()) return;
        String name = recipient("contact"), number = recipient("number");
        String reason = HaleySensorAlerts.blocked(app,name,number);
        if (reason != null) { HaleySensorAlerts.failure(app,"Text not sent. "+reason); return; }
        String token = java.util.UUID.randomUUID().toString();
        check.begin(token,name,number);
        boolean shown = HaleySensorAlerts.fallAsk(app,token);
        HaleySensorAlerts.askAloud(app, token, shown);
        if (shown) startWait(token);
    }

    static synchronized void spoken(String token, boolean ok) {
        if (!check.matches(token)) return;
        if (ok) startWait(token);
        else {
            fallOk(token);
            HaleySensorAlerts.failure(app,"I could not ask about a possible fall. No text was sent.");
        }
    }

    private static void startWait(String token) {
        fallSend = () -> fallHelp(token);
        if (!work.postDelayed(fallSend,60_000)) fallOk(token);
    }

    static synchronized boolean fallHelp(String token) {
        if (!check.matches(token)) return false;
        if (fallSend != null) work.removeCallbacks(fallSend);
        fallSend = null;
        HaleySensorAlerts.fallSettled(app);
        String name = recipient("contact"), number = recipient("number");
        boolean sent = check.send(token,fallOn(),name,number, () ->
            HaleySensorAlerts.blocked(app,name,number) == null &&
            HaleySensorAlerts.sendText(app,number,
                "Haley fall check: I may have fallen. Please try to reach me. This automatic check can be wrong."));
        if (!sent) HaleySensorAlerts.failure(app,"Fall check text not sent. Check the contact, Text permission and wake listening.");
        return sent;
    }

    private static boolean falling(boolean want) {
        SensorManager sm = app.getSystemService(SensorManager.class);
        Sensor s = sm == null ? null : sm.getDefaultSensor(Sensor.TYPE_ACCELEROMETER);
        if (fallEar != null && (!want || s == null)) {
            if (sm != null) sm.unregisterListener(fallEar);
            fallEar = null;
        }
        if (!want || s == null || fallEar != null) return s != null;
        final Fall fall = new Fall();
        fallEar = new SensorEventListener() {
            @Override public void onSensorChanged(SensorEvent e) {
                double x = e.values[0], y = e.values[1], z = e.values[2];
                double mag = Math.sqrt(x * x + y * y + z * z);
                synchronized (HaleyContextWatch.class) {
                    if (this != fallEar) return;
                    if (!HaleyBackgroundWakeService.listening()) { fallOk(null); return; }
                    if (fall.see(mag, e.timestamp / 1_000_000L)) fallBegin();
                }
            }
            @Override public void onAccuracyChanged(Sensor sensor, int a) { }
        };
        try {
            if (sm.registerListener(fallEar, s, SensorManager.SENSOR_DELAY_GAME, work)) return true;
        } catch (RuntimeException unavailable) { /* No live watch without registration. */ }
        fallEar = null;
        return false;
    }

    // ---- places (LocationManager proximity alerts) ----------------------------------------------

    private static SharedPreferences known() { return app.getSharedPreferences("haley_context_places", Context.MODE_PRIVATE); }

    /** A private key for this exact place, not a prior location with the same name. */
    private static String filed(String name, double lat, double lon) {
        return "p." + HaleySensorStreams.hash(app, "place:" + name + "/" + Double.toHexString(lat) + "/" + Double.toHexString(lon));
    }

    private static Boolean inside(String key) {
        if (known().getAll().size() > 0 && !known().contains("hashed")) known().edit().clear().putBoolean("hashed", true).apply();
        return known().contains(key) ? (Boolean) known().getBoolean(key, false) : null;
    }

    private static void clearPlaceAlerts(LocationManager lm) {
        placeEpoch = null;
        placeKeys.clear();
        for (PendingIntent p : alerts) {
            try { if (lm != null) lm.removeProximityAlert(p); } catch (SecurityException ignored) { }
            p.cancel();
        }
        alerts.clear();
    }

    private static synchronized void receivePlace(Intent i) {
        Uri data = i.getData();
        List<String> path = data == null ? List.of() : data.getPathSegments();
        if (path.size() != 2 || !activePlace(placeEpoch, placeKeys.keySet(), path.get(0), path.get(1))
                || !i.hasExtra(LocationManager.KEY_PROXIMITY_ENTERING)
                || !granted(Manifest.permission.ACCESS_FINE_LOCATION, 23)
                || !granted(Manifest.permission.ACCESS_BACKGROUND_LOCATION, 29)) return;
        String name = path.get(1), key = placeKeys.get(name);
        boolean entering = i.getBooleanExtra(LocationManager.KEY_PROXIMITY_ENTERING, false);
        boolean real = moved(inside(key), entering, SystemClock.elapsedRealtime() - placesSince);
        known().edit().putBoolean("hashed", true).putBoolean(key, entering).apply();
        if (real) say("place", entering ? "arrive" : "leave", name);
    }

    private static boolean places(List<Map<String, Object>> list) {
        LocationManager lm = app.getSystemService(LocationManager.class);
        boolean may = lm != null && granted(Manifest.permission.ACCESS_FINE_LOCATION, 23)
                && granted(Manifest.permission.ACCESS_BACKGROUND_LOCATION, 29);
        String want = may ? String.valueOf(list) : "";
        if (want.equals(placesNow)) return may && (list.isEmpty() || !placeKeys.isEmpty());
        placesNow = want;
        clearPlaceAlerts(lm);
        if (!may || list.isEmpty()) {
            if (placeHeard != null) unlisten(placeHeard);
            placeHeard = null;
            known().edit().clear().apply();
            return may;
        }
        if (placeHeard == null) {
            placeHeard = new BroadcastReceiver() {
                @Override public void onReceive(Context c, Intent i) { receivePlace(i); }
            };
            IntentFilter f = new IntentFilter(PLACE_ACTION);
            f.addDataScheme("haley-place");
            listen(placeHeard, f, false);
        }
        placesSince = SystemClock.elapsedRealtime();
        placeEpoch = UUID.randomUUID().toString();
        try {
            final long nowNs = SystemClock.elapsedRealtimeNanos();
            final List<Location> fixes = new ArrayList<>();
            for (String provider : lm.getProviders(true)) {
                Location fix = lm.getLastKnownLocation(provider);
                if (fix != null && fix.hasAccuracy()
                        && Double.isFinite(fix.getLatitude()) && Math.abs(fix.getLatitude()) <= 90
                        && Double.isFinite(fix.getLongitude()) && Math.abs(fix.getLongitude()) <= 180) fixes.add(fix);
            }
            fixes.sort((a, b) -> Long.compare(b.getElapsedRealtimeNanos(), a.getElapsedRealtimeNanos()));
            int code = 7300;
            for (Map<String, Object> place : list) {
                Object rawName = place.get("name"), lat = place.get("lat"), lon = place.get("lon");
                if (!(rawName instanceof String) || !(lat instanceof Number) || !(lon instanceof Number)) continue;
                String name = (String) rawName;
                double la = ((Number) lat).doubleValue(), lo = ((Number) lon).doubleValue();
                if (name.isEmpty() || placeKeys.containsKey(name)
                        || !Double.isFinite(la) || !Double.isFinite(lo)
                        || Math.abs(la) > 90 || Math.abs(lo) > 180) continue;
                String key = filed(name, la, lo);
                for (Location fix : fixes) {
                    float[] far = new float[1];
                    Location.distanceBetween(fix.getLatitude(), fix.getLongitude(), la, lo, far);
                    Boolean baseline = placeBaseline(far[0], fix.getAccuracy(), fix.getElapsedRealtimeNanos(), nowNs);
                    if (baseline != null) {
                        known().edit().putBoolean("hashed", true).putBoolean(key, baseline).apply();
                        break;
                    }
                }
                Intent i = new Intent(PLACE_ACTION).setPackage(app.getPackageName())
                        .setData(new Uri.Builder().scheme("haley-place").authority("named")
                                .appendPath(placeEpoch).appendPath(name).build());
                // Android writes "entering" into it. The receiver accepts only the live registration.
                PendingIntent alert = PendingIntent.getBroadcast(app, code++, i, PendingIntent.FLAG_UPDATE_CURRENT
                        | (Build.VERSION.SDK_INT >= 31 ? PendingIntent.FLAG_MUTABLE : 0));
                alerts.add(alert);
                lm.addProximityAlert(la, lo, RADIUS_M, -1, alert);
                placeKeys.put(name, key);
            }
        } catch (SecurityException | IllegalArgumentException off) {
            clearPlaceAlerts(lm);
            placesNow = "";
            return false;
        }
        final Set<String> live = new HashSet<>(placeKeys.values());
        final SharedPreferences.Editor prune = known().edit();
        for (String key : known().getAll().keySet()) if (key.startsWith("p.") && !live.contains(key)) prune.remove(key);
        prune.apply();
        return !placeKeys.isEmpty();
    }
}
