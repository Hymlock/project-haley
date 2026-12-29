package com.local.haley.agent;

import android.Manifest;
import android.content.Context;
import android.hardware.Sensor;
import android.hardware.SensorEvent;
import android.hardware.SensorEventListener;
import android.hardware.SensorManager;
import android.location.Location;
import android.location.LocationListener;
import android.location.LocationManager;
import android.net.wifi.WifiInfo;
import android.net.wifi.WifiManager;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.HandlerThread;
import android.os.Looper;
import android.os.PowerManager;
import android.os.SystemClock;

import java.util.ArrayList;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;

import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.EventChannel;

/**
 * Sensors read live for a page the owner is looking at (haley/sensor_live). The listener names
 * what it wants, {keys: [catalog keys or "sensor:&lt;type&gt;"], fast: bool}; each reading comes as
 * {k, v: [numbers], a: accuracy}. Nothing is recorded, and everything stops when the page closes
 * or asks for something else. A sensor the phone does not have, or a permission that is not held,
 * is told once as {k, none: why}; a value is never made up.
 */
public final class HaleySensorLive implements EventChannel.StreamHandler {
    private final Context c;
    private final Handler main = new Handler(Looper.getMainLooper());
    private Run run;
    private static final Set<HaleySensorLive> ACTIVE = new HashSet<>();
    private static final Handler UI = new Handler(Looper.getMainLooper());
    // Process startup is also a cut for OS caches surviving an app restart.
    private static final HaleySensorResetFence FENCE = new HaleySensorResetFence(SystemClock.elapsedRealtimeNanos());
    // Flutter retains the active sink; detached engines need not stay alive.
    private static final Set<EventChannel.EventSink> RESET_SINKS =
            java.util.Collections.newSetFromMap(new java.util.WeakHashMap<>());

    static boolean accepts(String key, long acquiredNanos) {
        return FENCE.accepts(key, acquiredNanos);
    }

    static long observationTime() { return SystemClock.elapsedRealtimeNanos(); }

    static void beginReset(String key) { FENCE.reset(key, observationTime()); }

    static Map<String, Object> currentColumns(Map<?, ?> capture, long requestedAt) {
        return FENCE.currentColumns(capture, requestedAt);
    }

    static void restart(String key) { restart(key, false, false); }

    static void restart(String key, boolean zero, boolean erased) {
        // Advance synchronously so work already queued in any app/card
        // listener cannot be retimestamped and published after this reset.
        final long cut = FENCE.reset(key, SystemClock.elapsedRealtimeNanos());
        UI.post(() -> {
            if (!FENCE.isAt(key, cut)) return;
            Map<String, Object> change = new HashMap<>();
            change.put("key", key);
            change.put("erased", erased);
            for (EventChannel.EventSink sink : new ArrayList<>(RESET_SINKS)) sink.success(change);
            for (HaleySensorLive live : ACTIVE) {
                Run r = live.run;
                if (r != null) r.restart(key, cut, zero);
            }
        });
    }

    /** A history-only delete does not reset a live device or its baseline. */
    static void historyChanged(String key) {
        UI.post(() -> {
            Map<String, Object> change = Map.of("key", key, "erased", true);
            for (EventChannel.EventSink sink : new ArrayList<>(RESET_SINKS)) sink.success(change);
        });
    }

    private HaleySensorLive(Context c) { this.c = c.getApplicationContext(); }

    public static void register(Context context, BinaryMessenger messenger) {
        new EventChannel(messenger, "haley/sensor_live").setStreamHandler(new HaleySensorLive(context));
        new EventChannel(messenger, "haley/sensor_resets").setStreamHandler(new EventChannel.StreamHandler() {
            private EventChannel.EventSink active;
            @Override public void onListen(Object args, EventChannel.EventSink sink) {
                onCancel(null);
                active = sink;
                RESET_SINKS.add(sink);
            }
            @Override public void onCancel(Object args) {
                if (active != null) RESET_SINKS.remove(active);
                active = null;
            }
        });
    }

    /** The Android sensor behind a catalog key, or -1 when it is read another way. */
    static int typeOf(String key) {
        switch (key) {
            case "light_lux": return Sensor.TYPE_LIGHT;
            case "pressure_hpa": return Sensor.TYPE_PRESSURE;
            case "room_c": return Sensor.TYPE_AMBIENT_TEMPERATURE;
            case "humidity_pct": return Sensor.TYPE_RELATIVE_HUMIDITY;
            case "movement_ms2": return Sensor.TYPE_ACCELEROMETER;
            case "heading_deg": return Sensor.TYPE_ROTATION_VECTOR;
            case "near": return Sensor.TYPE_PROXIMITY;
            case "steps_total": return Sensor.TYPE_STEP_COUNTER;
            case "magnetic_ut": return Sensor.TYPE_MAGNETIC_FIELD;
            case "turn_dps": return Sensor.TYPE_GYROSCOPE;
            default:
                if (key.startsWith("sensor:")) {
                    try { return Integer.parseInt(key.substring(7)); } catch (NumberFormatException e) { return -1; }
                }
                return -1;
        }
    }

    /** What a sensor event says in the catalog's own terms; the first number is the stream's figure. */
    static double[] figures(int type, float[] v) {
        switch (type) {
            case Sensor.TYPE_ACCELEROMETER:
            case Sensor.TYPE_MAGNETIC_FIELD: {
                double m = Math.sqrt(v[0] * v[0] + v[1] * v[1] + v[2] * v[2]);
                return new double[]{m, v[0], v[1], v[2]};
            }
            case Sensor.TYPE_GYROSCOPE: {
                double x = Math.toDegrees(v[0]), y = Math.toDegrees(v[1]), z = Math.toDegrees(v[2]);
                return new double[]{Math.sqrt(x * x + y * y + z * z), x, y, z};
            }
            case Sensor.TYPE_ROTATION_VECTOR: {
                float[] m = new float[9], o = new float[3];
                // Some phones send five numbers, which older Android refuses.
                SensorManager.getRotationMatrixFromVector(m, v.length > 4 ? new float[]{v[0], v[1], v[2], v[3]} : v);
                SensorManager.getOrientation(m, o);
                return new double[]{(Math.toDegrees(o[0]) + 360) % 360, Math.toDegrees(o[1]), Math.toDegrees(o[2])};
            }
            default: {
                double[] out = new double[v.length];
                for (int i = 0; i < v.length; i++) out[i] = v[i];
                return out;
            }
        }
    }

    /** Magnetic bearing of the phone's physical top edge, not true north. */
    static double[] heading(float[] vector) {
        if (!HaleyCompassProof.vector(vector)) return null;
        float[] m = new float[9], o = new float[3];
        SensorManager.getRotationMatrixFromVector(m,
                vector.length > 4 ? new float[]{vector[0], vector[1], vector[2], vector[3]} : vector);
        if (!HaleyCompassProof.hasHorizontalDirection(m[1], m[4])) return null;
        SensorManager.getOrientation(m, o);
        return new double[]{(Math.toDegrees(o[0]) + 360) % 360, Math.toDegrees(o[1]), Math.toDegrees(o[2])};
    }

    @Override public synchronized void onListen(Object args, EventChannel.EventSink sink) {
        stop();
        List<String> keys = new ArrayList<>();
        boolean fast = false;
        if (args instanceof Map) {
            Object k = ((Map<?, ?>) args).get("keys");
            if (k instanceof List) for (Object o : (List<?>) k) keys.add(String.valueOf(o));
            fast = Boolean.TRUE.equals(((Map<?, ?>) args).get("fast"));
        }
        run = new Run(keys, fast, sink);
        run.start();
        ACTIVE.add(this);
    }

    @Override public synchronized void onCancel(Object args) {
        ACTIVE.remove(this);
        stop();
    }

    private void stop() {
        if (run != null) run.end();
        run = null;
    }

    private final class Run implements SensorEventListener, LocationListener {
        private final List<String> keys;
        private final long gap;
        private final long opened = observationTime();
        private final EventChannel.EventSink sink;
        private final HandlerThread thread = new HandlerThread("haley-sensor-live");
        private final SensorManager sensors = c.getSystemService(SensorManager.class);
        private final LocationManager places = c.getSystemService(LocationManager.class);
        private final Map<Integer, String> byType = new HashMap<>();
        private final Map<Integer, Long> told = new HashMap<>();
        void restart(String key, long cut, boolean zero) {
            if (!keys.contains(key) || over || !FENCE.isAt(key, cut)) return;
            Map<String, Object> reset = new HashMap<>();
            reset.put("k", key);
            reset.put("reset", true);
            reset.put("zero", zero);
            sink.success(reset);
            work.post(() -> {
                if (over || !FENCE.isAt(key, cut)) return;
                if (sensors == null) return;
                Sensor sensor = liveSensor(key);
                if (sensor == null || !key.equals(byType.get(sensor.getType()))) return;
                told.remove(sensor.getType());
                sensors.unregisterListener(this, sensor);
                try {
                    if (!sensors.registerListener(this, sensor,
                            gap < 100 ? SensorManager.SENSOR_DELAY_GAME : SensorManager.SENSOR_DELAY_UI, work)) {
                        none(key, "The phone would not restart this reading.");
                    }
                } catch (SecurityException refused) {
                    none(key, "Android did not allow a new reading.");
                }
            });
        }

        private boolean fresh(String key, long time) {
            return accepts(key, time) && (!key.equals("lat") || accepts("lon", time));
        }
        private final Set<String> polled = new HashSet<>(), located = new HashSet<>();
        private Handler work;
        private volatile boolean over;

        Run(List<String> keys, boolean fast, EventChannel.EventSink sink) {
            this.keys = keys;
            this.gap = fast ? 30 : 200;
            this.sink = sink;
        }

        private Sensor liveSensor(String key) {
            if (sensors == null) return null;
            Sensor sensor = sensors.getDefaultSensor(typeOf(key));
            if (sensor == null && key.equals("heading_deg"))
                sensor = sensors.getDefaultSensor(Sensor.TYPE_GEOMAGNETIC_ROTATION_VECTOR);
            return sensor;
        }

        void start() {
            thread.start();
            work = new Handler(thread.getLooper());
            for (String k : keys) {
                int type = typeOf(k);
                if (type >= 0) {
                    Sensor s = liveSensor(k);
                    if (s == null) { none(k, "This phone has no such sensor."); continue; }
                    if (type == Sensor.TYPE_STEP_COUNTER && Build.VERSION.SDK_INT >= 29 && !HaleySensorStreams.granted(c, Manifest.permission.ACTIVITY_RECOGNITION)) {
                        none(k, "Needs the Physical activity permission.");
                        continue;
                    }
                    byType.put(s.getType(), k);
                    try {
                        if (!sensors.registerListener(this, s, gap < 100 ? SensorManager.SENSOR_DELAY_GAME : SensorManager.SENSOR_DELAY_UI, work)) {
                            none(k, "The phone lists this sensor but would not start it.");
                        }
                    } catch (SecurityException refused) {
                        none(k, "Android did not allow this sensor.");
                    }
                } else if (k.startsWith("gatt_") || k.startsWith("battery_") || k.equals("charging") || k.equals("thermal_status") || k.equals("wifi_rssi") || k.equals("screen_on") || k.equals("storage_free_gb")) {
                    polled.add(k);
                } else if (k.equals("lat") || k.equals("speed_ms") || k.equals("place_accuracy_m")) {
                    located.add(k);
                } else {
                    none(k, "Read at each recording round, not live.");
                }
            }
            for(String k:polled) if(k.startsWith("gatt_")) { HaleyGatt.refresh(c);break; }
            if (!polled.isEmpty()) work.post(this::poll);
            if (!located.isEmpty()) locate();
        }

        void end() {
            over = true;
            if (sensors != null) sensors.unregisterListener(this);
            if (places != null) try { places.removeUpdates(this); } catch (SecurityException ignored) { }
            thread.quitSafely();
        }

        private void send(Map<String, Object> e, long when) {
            main.post(() -> { if (!over && fresh((String) e.get("k"), when)) sink.success(e); });
        }

        private void none(String k, String why) { noneAt(k, SystemClock.elapsedRealtimeNanos(), why); }

        private void noneAt(String k, long when, String why) {
            Map<String, Object> e = new HashMap<>();
            e.put("k", k);
            e.put("none", why);
            send(e, when);
        }

        private void valueAt(String k, long when, int accuracy, double... v) {
            List<Double> list = new ArrayList<>();
            for (double d : v) { if (Double.isNaN(d) || Double.isInfinite(d)) return; list.add(d); }
            Map<String, Object> e = new HashMap<>();
            e.put("k", k);
            e.put("v", list);
            e.put("a", accuracy);
            send(e, when);
        }

        @Override public void onSensorChanged(SensorEvent e) {
            int type = e.sensor.getType();
            long now = SystemClock.elapsedRealtime();
            Long was = told.get(type);
            if (was != null && now - was < gap) return;
            told.put(type, now);
            String k = byType.get(type);
            if (k == null || !fresh(k, e.timestamp)) return;
            if (k.equals("near")) valueAt(k, e.timestamp, e.accuracy, e.values[0] < Math.min(5f, e.sensor.getMaximumRange()) ? 1 : 0);
            else if (k.equals("steps_total")) {
                long time = e.timestamp;
                Double steps = HaleySteps.live(c, e.values[0], time);
                if (steps != null) {
                    Map<String, Object> reading = new HashMap<>();
                    reading.put("k", k);
                    reading.put("v", java.util.Collections.singletonList(steps));
                    reading.put("a", e.accuracy);
                    main.post(() -> { if (!over && fresh(k, time) && HaleySteps.current(time)) sink.success(reading); });
                }
            }
            else if (k.equals("heading_deg")) {
                if (!HaleyCompassProof.fresh(e.timestamp, opened, observationTime())) return;
                double[] bearing = heading(e.values);
                if (bearing == null || e.accuracy < SensorManager.SENSOR_STATUS_ACCURACY_MEDIUM) {
                    noneAt(k, e.timestamp, "Compass uncertain. Hold the phone flat and away from metal.");
                } else valueAt(k, e.timestamp, e.accuracy, bearing);
            } else valueAt(k, e.timestamp, e.accuracy, figures(type, e.values));
        }

        @Override public void onAccuracyChanged(Sensor s, int accuracy) { }

        private void poll() {
            if (over) return;
            final long observed = SystemClock.elapsedRealtimeNanos();
            Map<String, Object> b = HaleyChargingTelemetry.read(c);
            for (String k : polled) {
                if(k.startsWith("gatt_")){
                    HaleyGatt.Sample reading=HaleyGatt.stamped(k);
                    if(reading==null || !fresh(k, reading.acquiredNanos))
                        noneAt(k,observed,"Waiting for a fresh reading from the selected sensor.");
                    else valueAt(k,reading.acquiredNanos,3,reading.value);
                    continue;
                }
                Object v = null;
                switch (k) {
                    case "battery_pct": v = b.get("batteryLevel"); break;
                    case "battery_c": v = b.get("temperatureC"); break;
                    case "battery_ma": v = b.get("currentMa"); break;
                    case "battery_w": v = HaleySensorStreams.watts(b); break;
                    case "charging": v = b.get("isCharging") instanceof Boolean ? (Object) (((Boolean) b.get("isCharging")) ? 1 : 0) : null; break;
                    case "thermal_status": {
                        PowerManager p = c.getSystemService(PowerManager.class);
                        if (p != null && Build.VERSION.SDK_INT >= 29) v = p.getCurrentThermalStatus();
                        break;
                    }
                    case "screen_on": v = HaleySensorStreams.screenOn(c); break;
                    case "storage_free_gb": v = HaleySensorStreams.freeGb(c); break;
                    case "wifi_rssi": v = rssi(); break;
                    default: break;
                }
                if (v instanceof Number) valueAt(k, observed, 3, ((Number) v).doubleValue());
                else noneAt(k, observed, k.equals("wifi_rssi") ? "Not connected to Wi-Fi." : "This phone did not report it.");
            }
            work.postDelayed(this::poll, 1000);
        }

        @SuppressWarnings("deprecation")
        private Integer rssi() {
            WifiManager w = c.getSystemService(WifiManager.class);
            try {
                WifiInfo i = w == null || !w.isWifiEnabled() ? null : w.getConnectionInfo();
                return i == null || i.getNetworkId() == -1 || i.getRssi() <= -127 ? null : i.getRssi();
            } catch (SecurityException refused) {
                return null;
            }
        }

        private void locate() {
            if (places == null || !HaleySensorStreams.granted(c, Manifest.permission.ACCESS_FINE_LOCATION)) {
                for (String k : located) none(k, "Needs the precise Location permission.");
                return;
            }
            boolean any = false;
            for (String p : new String[]{LocationManager.GPS_PROVIDER, LocationManager.NETWORK_PROVIDER}) {
                try {
                    if (!places.isProviderEnabled(p)) continue;
                    places.requestLocationUpdates(p, 1000, 0, this, thread.getLooper());
                    any = true;
                } catch (SecurityException | IllegalArgumentException refused) { /* the other one may do */ }
            }
            if (!any) for (String k : located) none(k, "Location is switched off on this phone.");
        }

        @Override public void onLocationChanged(Location l) {
            final long observed = l.getElapsedRealtimeNanos();
            if (located.contains("lat")) valueAt("lat", observed, 3, l.getLatitude(), l.getLongitude(), l.hasAltitude() ? l.getAltitude() : 0, l.hasAltitude() ? 1 : 0);
            if (located.contains("place_accuracy_m") && l.hasAccuracy()) valueAt("place_accuracy_m", observed, 3, l.getAccuracy());
            if (located.contains("speed_ms") && l.hasSpeed()) valueAt("speed_ms", observed, 3, l.getSpeed());
        }
        // Older Android calls these, and crashes when they are missing.
        @Override public void onStatusChanged(String p, int s, Bundle b) { }
        @Override public void onProviderEnabled(String p) { }
        @Override public void onProviderDisabled(String p) { }
    }
}
