package com.local.haley.agent;

import android.Manifest;
import android.app.AlarmManager;
import android.app.PendingIntent;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.content.pm.PackageManager;
import android.hardware.Sensor;
import android.location.Location;
import android.location.LocationManager;
import android.os.Build;
import android.os.PowerManager;
import android.os.SystemClock;
import android.util.Base64;

import com.local.haley.agent.memory.AndroidKeystoreAead;
import com.local.haley.agent.memory.SealedMemoryStore;

import org.json.JSONObject;

import java.io.BufferedReader;
import java.io.File;
import java.io.FileReader;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.text.SimpleDateFormat;
import java.util.ArrayList;
import java.util.Date;
import java.security.GeneralSecurityException;
import java.util.HashMap;
import java.util.HashSet;
import java.util.Iterator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;

/**
 * The sensor record (Stage 5 core, owner Dec 9: "tracking the sensors over time is the main
 * benefit"). Every 15 minutes, for each group the owner switched on (all off by default; the
 * switches are HaleySensorGate keys), one real reading of each stream in it is appended to
 * HaleySensorStore in Haley's private storage, sealed under a Keystore key of its own. Nothing
 * leaves the phone. The day files of the earlier record are brought into the store once, checked
 * value by value, and only then removed. Haley's tools query it by stream and time (haley/sensor_record) to chart,
 * compare and correlate it. A reading the phone cannot give is left out, never filled in.
 *
 * <p>Built on what was there: HaleySensorFacts.read (one reading of a sensor), the battery numbers
 * of HaleyChargingTelemetry, AndroidKeystoreAead, and an inexact AlarmManager repeat (no exact
 * alarm, no wake-up beyond what Android batches).
 */
public final class HaleySensorRecord {
    private HaleySensorRecord() {}

    static final long EVERY_MS = 15 * 60 * 1000L;
    private static final String KEY_ALIAS = "haley.sensor_record.v1";
    private static final byte[] AAD = "haley-sensor-record-v1".getBytes(StandardCharsets.UTF_8);
    /** Groups, as the sensor switches name them (FlutterSharedPreferences "flutter.haley_sensor_<g>_allowed"). */
    static final String[] GROUPS = {"environment", "battery", "motion", "step_tracking", "health_connect", "sound_events", "nearby_radios", "uwb_ranging", "precise_location", "phone_state"};

    /** The streams each group writes: switching a group off closes these, so a late round writes nothing. */
    static final Map<String, String[]> STREAMS = new LinkedHashMap<>();
    static {
        STREAMS.put("environment", new String[]{"camera_bpm", "light_lux", "pressure_hpa", "room_c", "humidity_pct", "thermal_status"});
        STREAMS.put("battery", new String[]{"battery_pct", "battery_c", "battery_ma", "battery_w", "charging"});
        STREAMS.put("motion", new String[]{"movement_ms2", "heading_deg", "near", "magnetic_ut", "turn_dps", "pickups"});
        STREAMS.put("step_tracking", new String[]{"steps_total"});
        STREAMS.put("nearby_radios", new String[]{"wifi_rssi", "wifi_count", "wifi_best_dbm", "wifi_fp", "wifi_rtt_aps", "wifi_rtt_m", "ble_count", "ble_best_dbm", "ble_fp", "ble_paired", "gatt_bpm", "gatt_body_c", "gatt_rpm", "gatt_battery", "gatt_air_c", "gatt_humidity", "gatt_pressure"});
        STREAMS.put("sound_events", new String[]{"sound_doorbell","sound_knock","sound_alarm","sound_siren","sound_baby","sound_dog","sound_glass","sound_water","sound_phone"});
        STREAMS.put("health_connect", new String[]{"health_steps"});
        STREAMS.put("uwb_ranging", new String[]{"uwb_available", "uwb_ready"});
        STREAMS.put("precise_location", new String[]{"lat", "lon", "place_accuracy_m", "speed_ms", "gnss_sats"});
        STREAMS.put("phone_state", new String[]{"screen_on", "storage_free_gb"});
    }
    /** Raw rows kept this many days by default; the 15-minute and daily summaries outlive them. */
    private static final Map<String, Integer> KEEP = new HashMap<>();
    static {
        KEEP.put("*", 90);
        for (String s : new String[]{"lat", "lon", "wifi_fp", "ble_fp"}) KEEP.put(s, 14);
    }
    /** A deleted span waits this long for the owner's undo, then is destroyed. */
    private static final long HOLD_MS = 24 * 60 * 60 * 1000L;

    private static HaleySensorStore store;
    private static volatile HaleySensorStore.Source sourceEpoch = new HaleySensorStore.Source();

    static HaleySensorStore.Capture beginReading() {
        return sourceEpoch.begin();
    }

    /** Not moved, not backed up: what this phone has seen of each store, and the switches as last armed. */
    private static SharedPreferences seen(Context c) {
        return c.getApplicationContext().getSharedPreferences("haley_sensor_anchor", Context.MODE_PRIVATE);
    }

    private static HaleySensorStore at(Context c, File dir) throws GeneralSecurityException {
        final SharedPreferences seen = seen(c);
        HaleySensorStore.Kinds kinds = new HaleySensorStore.Kinds();
        kinds.counters.add("steps_total");
        kinds.counters.add("pickups");
        kinds.directions.add("heading_deg");
        // The phone's list of deletes lives beside the store, never in it: whatever replaces the folder, they still hold.
        return new HaleySensorStore(dir, new File(c.getFilesDir(), "sensor-forgotten"), aead(), new HaleySensorStore.Anchor() {
            @Override public long get(String id) { return seen.getLong("gen." + id, 0); }
            @Override public void set(String id, long generation) { seen.edit().putLong("gen." + id, generation).commit(); }
        }, kinds);
    }

    /** The one store. An older copy put in its place opens "stale" and answers nothing until the owner accepts it. */
    static synchronized HaleySensorStore store(Context c) throws IOException, GeneralSecurityException {
        if (store == null) {
            HaleySensorStore s = at(c, new File(c.getFilesDir(), "sensor-store"));
            s.open();
            sourceEpoch.bind(s);
            store = s;
        }
        if (!store.stale()) {
            bringIn(c, store);
            scrubSensorFindings(store);
        }
        return store;
    }

    private static final String SENSOR_FINDINGS = "sensor_findings";

    // Findings store catalog keys, not Bluetooth source IDs. A pre-erase
    // finding that names the same metric cannot be safely attributed to a
    // different device, so discard that finding, not the other device's rows.
    private static byte[] filterSensorFindings(HaleySensorStore s, byte[] bytes) {
        if (bytes == null) return null;
        Map<String, Long> cuts = s.sensorFindingCutoffs();
        if (cuts.isEmpty()) return bytes;
        try {
            JSONObject root = new JSONObject(new String(bytes, StandardCharsets.UTF_8));
            long at = root.optLong("at", Long.MIN_VALUE);
            Set<String> expired = new HashSet<>();
            for (Map.Entry<String, Long> cut : cuts.entrySet()) {
                if (at <= cut.getValue()) expired.add(cut.getKey().split("[.]", 2)[0]);
            }
            if (expired.isEmpty()) return bytes;
            // A global erasure invalidates the entire stale analysis,
            // including feedback or an offer no longer attached to a row.
            if (expired.contains("*")) return "{}".getBytes(StandardCharsets.UTF_8);
            org.json.JSONArray old = root.optJSONArray("found");
            if (old == null) return bytes;
            org.json.JSONArray kept = new org.json.JSONArray();
            Set<String> gone = new HashSet<>();
            for (int i = 0; i < old.length(); i++) {
                JSONObject fact = old.optJSONObject(i);
                if (fact == null) continue;
                org.json.JSONArray keys = fact.optJSONArray("keys");
                boolean covered = keys == null || keys.length() == 0;
                if (keys != null) for (int k = 0; k < keys.length(); k++) {
                    if (expired.contains(keys.optString(k))) covered = true;
                }
                // A reading used only to select or filter rows still
                // contributed to the finding. Keep the persisted erasure
                // scope in step with the in-memory chart and speech scope.
                JSONObject query = fact.optJSONObject("query");
                if (query == null) covered = true;
                else {
                    org.json.JSONArray streams = query.optJSONArray("streams");
                    if (streams == null || streams.length() == 0) covered = true;
                    else for (int k = 0; k < streams.length(); k++) {
                        if (expired.contains(streams.optString(k))) covered = true;
                    }
                    org.json.JSONArray filters = query.optJSONArray("filters");
                    if (filters == null && query.has("filters") && !query.isNull("filters")) covered = true;
                    if (filters != null) for (int k = 0; k < filters.length(); k++) {
                        JSONObject filter = filters.optJSONObject(k);
                        if (filter == null || expired.contains(filter.optString("key"))) covered = true;
                    }
                }
                if (covered) gone.add(fact.optString("id"));
                else kept.put(fact);
            }
            root.put("found", kept);
            // Aggregate coverage and the refresh delay both described the old record.
            root.remove("at");
            root.remove("days");
            root.remove("tested");
            root.remove("offered");
            if (gone.contains(root.optString("offeredId"))) root.remove("offeredId");
            JSONObject opinions = root.optJSONObject("opinions");
            if (opinions != null) for (String id : gone) opinions.remove(id);
            return root.toString().getBytes(StandardCharsets.UTF_8);
        } catch (org.json.JSONException malformed) {
            return null; // Never disclose an unparseable stale derivative.
        }
    }

    private static void scrubSensorFindings(HaleySensorStore s) throws IOException, GeneralSecurityException {
        synchronized (s) {
            byte[] before = s.getBlob(SENSOR_FINDINGS);
            byte[] after = filterSensorFindings(s, before);
            if (!java.util.Arrays.equals(before, after)) s.putBlob(SENSOR_FINDINGS, after);
        }
    }

    /** After the folder was replaced or erased underneath: the next use opens it afresh. */
    public static synchronized void dropped() {
        store = null;
        sourceEpoch.invalidate();
        sourceEpoch = new HaleySensorStore.Source();
    }

    /** Everything the owner can still see, in plain parts, for HaleyMove's own sealed file. */
    public static Map<String, byte[]> moving(Context c) throws IOException, GeneralSecurityException {
        HaleySensorStore s = store(c.getApplicationContext());
        synchronized (s) {
            if (s.stale()) return new HashMap<>();
            scrubSensorFindings(s);
            return s.exportPlain();
        }
    }

    /** Builds the arriving store in [dir], sealed with this phone's key. It switches nothing on. */
    public static void arriving(Context c, File dir, Map<String, byte[]> parts) throws IOException, GeneralSecurityException {
        //noinspection ResultOfMethodCallIgnored
        dir.mkdirs();
        at(c.getApplicationContext(), dir).importPlain(parts);
    }

    static int bootCount(Context c) {
        try { return android.provider.Settings.Global.getInt(c.getContentResolver(), android.provider.Settings.Global.BOOT_COUNT); }
        catch (Exception e) { return 0; }
    }

    private static HaleySensorStore.Row rowOf(JSONObject j, long token) throws org.json.JSONException {
        HaleySensorStore.Row r = new HaleySensorStore.Row(j.optLong("t"), token);
        for (Iterator<String> k = j.keys(); k.hasNext(); ) {
            String name = k.next();
            if (name.equals("t")) continue;
            Object v = j.get(name);
            if (v instanceof Number) r.put(name, ((Number) v).doubleValue());
            else if (v instanceof Boolean) r.put(name, ((Boolean) v) ? 1 : 0);
            else r.put(name, String.valueOf(v));
        }
        return r;
    }

    /**
     * The earlier record's day files, one at a time: rows not yet in the store are written, then
     * every value is checked to be there as it was, and only then is the file removed. Cut off at
     * any point, the next run finishes it and doubles nothing. Rows carry boot -1: "earlier record".
     */
    private static void bringIn(Context c, HaleySensorStore s) {
        File[] days = days(c);
        if (days.length == 0) return;
        java.util.Arrays.sort(days);
        for (File f : days) {
            try {
                List<HaleySensorStore.Row> rows = new ArrayList<>();
                long token = s.token();
                for (String line : new String(opened(f), StandardCharsets.UTF_8).split("\n")) {
                    if (line.isEmpty()) continue;
                    try {
                        HaleySensorStore.Row r = rowOf(new JSONObject(line), token);
                        r.boot = -1;
                        if (r.t > 0 && !r.values.isEmpty()) rows.add(r);
                    } catch (org.json.JSONException foreign) { /* skipped, as the old reader did */ }
                }
                s.appendNew(rows);
                if (s.holds(rows)) {
                    //noinspection ResultOfMethodCallIgnored
                    f.delete();
                }
            } catch (IOException | GeneralSecurityException | RuntimeException e) {
                try { HaleyDiagnostics.init(c); HaleyDiagnostics.line("earlier sensor day not brought in: " + e.getClass().getSimpleName()); }
                catch (RuntimeException ignored) { }
            }
        }
    }

    private static SharedPreferences flutter(Context c) {
        return c.getApplicationContext().getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE);
    }

    /** The owner paused the whole record; the switches stay as they were. */
    static boolean paused(Context c) {
        return flutter(c).getBoolean("flutter.haley_sensor_paused", false);
    }

    /** The streams being recorded now: the group's switch is on and the stream's own switch is not off. */
    static Set<String> live(Context c) {
        Set<String> out = new HashSet<>();
        SharedPreferences f = flutter(c);
        if (paused(c)) return out;
        for (Map.Entry<String, String[]> g : STREAMS.entrySet()) {
            if (!on(c, g.getKey())) continue;
            for (String s : g.getValue()) if (!f.getBoolean("flutter.haley_sensor_off_" + s, false)) out.add(s);
        }
        return out;
    }

    /** Closes every stream stopped since the last look (group off, its own switch off, or a pause), so a round already reading writes none of it. */
    private static void closeStopped(Context c) {
        SharedPreferences seen = seen(c);
        Set<String> now = live(c);
        Set<String> stopped = new HashSet<>(seen.getStringSet("live", new HashSet<String>()));
        stopped.removeAll(now);
        if (!stopped.isEmpty()) {
            try {
                store(c).close(HaleyGatt.includingPast(c,stopped));
            } catch (IOException | GeneralSecurityException | RuntimeException failed) {
                return; // not recorded as seen: the next arm tries again, and nothing new is read for what is off
            }
        }
        seen.edit().putStringSet("live", now).commit();
    }

    /**
     * What the phone says about its own parts, for each need the catalog names: "sensor:<type>",
     * "feature:<name>", "api:<level>", "battery_current", "always". Read from what the phone
     * declares; nothing is switched on.
     */
    static Map<String, Object> capabilities(Context c, List<?> needs) {
        Map<String, Object> out = new HashMap<>();
        android.hardware.SensorManager sm = c.getSystemService(android.hardware.SensorManager.class);
        if (needs == null) return out;
        for (Object o : needs) {
            String need = String.valueOf(o);
            Map<String, Object> f = new HashMap<>();
            boolean has = false;
            String note = null;
            try {
                if (need.equals("sound_tags")) {
                    has = HaleySoundEvents.available(c);
                } else if (need.equals("always")) {
                    has = true;
                } else if (need.startsWith("sensor:")) {
                    Sensor s = sm == null ? null : sm.getDefaultSensor(Integer.parseInt(need.substring(7)));
                    has = s != null;
                    if (s != null) {
                        f.put("name", s.getName());
                        f.put("maker", s.getVendor());
                        f.put("wakeUp", s.isWakeUpSensor());
                        f.put("fifo", s.getFifoMaxEventCount());
                        f.put("powerMa", (double) s.getPower());
                        f.put("range", (double) s.getMaximumRange());
                        f.put("step", (double) s.getResolution());
                    } else {
                        note = "This phone has no such sensor.";
                    }
                } else if (need.startsWith("feature:")) {
                    has = c.getPackageManager().hasSystemFeature(need.substring(8));
                    if (!has) note = "This phone does not have the part for it.";
                } else if (need.startsWith("api:")) {
                    int level = Integer.parseInt(need.substring(4));
                    has = Build.VERSION.SDK_INT >= level;
                    if (!has) note = "This needs a newer Android than this phone has.";
                } else if (need.equals("battery_current")) {
                    android.os.BatteryManager bm = c.getSystemService(android.os.BatteryManager.class);
                    int ua = bm == null ? Integer.MIN_VALUE : bm.getIntProperty(android.os.BatteryManager.BATTERY_PROPERTY_CURRENT_NOW);
                    has = ua != Integer.MIN_VALUE;
                    if (!has) note = "This phone does not report its battery current.";
                    else if (ua == 0) note = "This phone reports a current of zero right now, so it may not measure it.";
                }
            } catch (RuntimeException e) {
                has = false;
            }
            f.put("has", has);
            if (note != null) f.put("note", note);
            out.put(need, f);
        }
        return out;
    }

    /** Every sensor this phone lists, the maker's own included: {type, name, maker, kind, powerMa, range, step, fifo, trigger}. */
    static List<Map<String, Object>> sensors(Context c) {
        List<Map<String, Object>> out = new ArrayList<>();
        android.hardware.SensorManager sm = c.getSystemService(android.hardware.SensorManager.class);
        if (sm == null) return out;
        Set<Integer> seen = new HashSet<>();
        for (Sensor s : sm.getSensorList(Sensor.TYPE_ALL)) {
            if (!seen.add(s.getType())) continue;
            Map<String, Object> m = new HashMap<>();
            m.put("type", s.getType());
            m.put("name", s.getName());
            m.put("maker", s.getVendor());
            m.put("kind", s.getStringType());
            m.put("powerMa", (double) s.getPower());
            m.put("range", (double) s.getMaximumRange());
            m.put("step", (double) s.getResolution());
            m.put("fifo", s.getFifoMaxEventCount());
            m.put("trigger", s.getReportingMode() == Sensor.REPORTING_MODE_ONE_SHOT);
            out.add(m);
        }
        return out;
    }

    static boolean on(Context c, String group) {
        SharedPreferences f = c.getApplicationContext().getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE);
        return f.getBoolean("flutter.haley_sensor_" + group + "_allowed", false);
    }

    static boolean anyOn(Context c) {
        for (String g : GROUPS) if (on(c, g)) return true;
        return false;
    }

    private static PendingIntent tick(Context c) {
        Intent i = new Intent(c, Tick.class).setPackage(c.getPackageName());
        return PendingIntent.getBroadcast(c, 7210, i, PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE);
    }

    /** Main process only. Wake may restart without the Flutter activity. */
    public static void restoreSound(Context c) {
        if (on(c, "sound_events")) HaleySoundEvents.refresh(c.getApplicationContext());
        HaleySteps.refresh(c);
        if (flutter(c).getBoolean("flutter.haley_sensor_fall",false)) HaleyContextWatch.alerts(c);
    }

    /** Starts or stops the repeat to match the switches. Safe to call at every app start. */
    public static void arm(Context context) {
        Context c = context.getApplicationContext();
        HaleyGatt.refresh(c);
        HaleySoundEvents.refresh(c);
        AlarmManager alarms = c.getSystemService(AlarmManager.class);
        new Thread(() -> closeStopped(c), "haley-sensor-arm").start();
        HaleySteps.refresh(c);
        HaleyContextWatch.alerts(c);
        if (alarms == null) return;
        if (anyOn(c) || HaleySensorAlerts.any(c)) {
            alarms.setInexactRepeating(AlarmManager.ELAPSED_REALTIME, SystemClock.elapsedRealtime() + 60_000L,
                    EVERY_MS, tick(c));
        } else {
            alarms.cancel(tick(c));
        }
    }

    private static synchronized Double historySteps(Context c, HaleySensorStore s, long started, Double total) {
        if (store != s || !HaleySensorLive.accepts("steps_total", started)) return null;
        if (s.waitingForStepOrigin() && !HaleySteps.canReset(c)) return null;
        return isolatedStepHistory(s, total);
    }

    // An optional Steps origin update must not drop unrelated readings or undo the
    // acknowledged deletion. The durable pending marker retries on a settled sample.
    static Double isolatedStepHistory(HaleySensorStore target, Double filteredTotal) {
        try {
            return target.historySteps(filteredTotal);
        } catch (IOException | GeneralSecurityException unavailable) {
            return null;
        }
    }

    /** One round of readings for the groups switched on; the map is what was written. */
    private static Map<String, Object> sample(Context c, HaleySensorStore s) {
        Map<String, Object> row = new HashMap<>();
        row.put("t", System.currentTimeMillis());
        if (on(c, "environment")) {
            put(row, "light_lux", HaleySensorFacts.read(c, Sensor.TYPE_LIGHT, "light_lux"));
            put(row, "pressure_hpa", HaleySensorFacts.read(c, Sensor.TYPE_PRESSURE, "pressure_hpa"));
            put(row, "room_c", HaleySensorFacts.read(c, Sensor.TYPE_AMBIENT_TEMPERATURE, "room_c"));
            put(row, "humidity_pct", HaleySensorFacts.read(c, Sensor.TYPE_RELATIVE_HUMIDITY, "humidity_pct"));
            PowerManager power = c.getSystemService(PowerManager.class);
            if (power != null && Build.VERSION.SDK_INT >= 29) row.put("thermal_status", power.getCurrentThermalStatus());
        }
        if (on(c, "battery")) {
            Map<String, Object> b = HaleyChargingTelemetry.read(c);
            copy(b, "batteryLevel", row, "battery_pct");
            copy(b, "temperatureC", row, "battery_c");
            copy(b, "currentMa", row, "battery_ma");
            Double watts = HaleySensorStreams.watts(b);
            if (watts != null) row.put("battery_w", watts);
            if (b.get("isCharging") instanceof Boolean) row.put("charging", ((Boolean) b.get("isCharging")) ? 1 : 0);
        }
        if (on(c, "phone_state")) {
            Integer lit = HaleySensorStreams.screenOn(c);
            if (lit != null) row.put("screen_on", lit);
            Double free = HaleySensorStreams.freeGb(c);
            if (free != null) row.put("storage_free_gb", free);
        }
        if (on(c, "motion")) HaleySensorStreams.motion(c, row);
        if (on(c, "nearby_radios")) {
            HaleySensorStreams.wifi(c, row);
            HaleySensorStreams.bluetooth(c, row);
            HaleyGatt.refresh(c);
            for(String key:live(c)) if(key.startsWith("gatt_")) {
                Double value=HaleyGatt.value(key);
                if(value!=null) row.put(key,value);
            }
        }
        if (on(c, "uwb_ranging")) HaleySensorStreams.uwb(c, row);
        if (live(c).contains("steps_total") && (Build.VERSION.SDK_INT < 29
                || c.checkSelfPermission(Manifest.permission.ACTIVITY_RECOGNITION) == PackageManager.PERMISSION_GRANTED)) {
            long started = HaleySensorLive.observationTime();
            Double lifetime = HaleySteps.sample(c);
            Double stepsTotal = historySteps(c, s, started, lifetime);
            if (stepsTotal != null) row.put("steps_total", stepsTotal);
        }
        if (on(c, "precise_location")
                && c.checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED) {
            LocationManager places = c.getSystemService(LocationManager.class);
            Location best = null;
            if (places != null) {
                for (String p : places.getProviders(true)) {
                    try {
                        Location l = places.getLastKnownLocation(p);
                        if (l != null && (best == null || l.getTime() > best.getTime())) best = l;
                    } catch (SecurityException ignored) { }
                }
            }
            // Only a fix from this round's quarter hour; an old one would say she was somewhere she was not.
            // None that fresh: ask for one (Android gives it in the background only with "Allow all the time").
            if (best == null || System.currentTimeMillis() - best.getTime() >= EVERY_MS) {
                best = HaleySensorStreams.currentFix(c);
            } else if (!HaleySensorLive.accepts("lat", best.getElapsedRealtimeNanos()) ||
                    !HaleySensorLive.accepts("lon", best.getElapsedRealtimeNanos()) ||
                    !HaleySensorLive.accepts("speed_ms", best.getElapsedRealtimeNanos()) ||
                    !HaleySensorLive.accepts("place_accuracy_m", best.getElapsedRealtimeNanos()) ||
                    !HaleySensorLive.accepts("gnss_sats", best.getElapsedRealtimeNanos())) {
                Location newer = HaleySensorStreams.currentFix(c);
                if (newer != null) best = newer;
            }
            if (best != null && System.currentTimeMillis() - best.getTime() < EVERY_MS) {
                final long acquired = best.getElapsedRealtimeNanos();
                if (HaleySensorLive.accepts("lat", acquired) && HaleySensorLive.accepts("lon", acquired)) {
                    row.put("lat", best.getLatitude());
                    row.put("lon", best.getLongitude());
                }
                if (best.hasAccuracy() && HaleySensorLive.accepts("place_accuracy_m", acquired))
                    row.put("place_accuracy_m", (double) best.getAccuracy());
                if (best.hasSpeed() && HaleySensorLive.accepts("speed_ms", acquired))
                    row.put("speed_ms", (double) best.getSpeed());
                // Satellites in view, as the fix itself reports them; no extra read.
                if (HaleySensorLive.accepts("gnss_sats", acquired)
                        && best.getExtras() != null && best.getExtras().containsKey("satellites")) {
                    row.put("gnss_sats", (double) best.getExtras().getInt("satellites"));
                }
            }
        }
        return row;
    }

    private static void put(Map<String, Object> row, String key, float[] v) {
        if (v != null && v.length > 0 && !Float.isNaN(v[0]) && !Float.isInfinite(v[0])) row.put(key, (double) v[0]);
    }

    private static void copy(Map<String, Object> from, String k, Map<String, Object> to, String as) {
        Object v = from.get(k);
        if (v instanceof Number) to.put(as, ((Number) v).doubleValue());
    }

    private static File dir(Context c) {
        File d = new File(c.getFilesDir(), "sensor-record");
        //noinspection ResultOfMethodCallIgnored
        d.mkdirs();
        return d;
    }

    private static String day(long t) {
        return new SimpleDateFormat("yyyy-MM-dd", Locale.US).format(new Date(t));
    }

    private static SealedMemoryStore.Aead aead() throws java.security.GeneralSecurityException {
        return AndroidKeystoreAead.getOrCreate(KEY_ALIAS, false);
    }

    /**
     * One round, start to finish. The store's token is taken before anything is read, so a stop
     * or a delete that lands while the sensors are being read wins: that round writes nothing of
     * what was stopped or deleted. Returns what was read.
     */
    static Map<String, Object> round(Context c) throws IOException {
        try {
            HaleySensorStore s = store(c);
            long token = s.token();
            final long requestedAt = HaleySensorLive.observationTime();
            HaleySteps.refresh(c);
            Map<String, Object> row = HaleySensorLive.currentColumns(sample(c, s), requestedAt);
            HaleyContextWatch.round(c, row, requestedAt);
            // A stream with its own switch off is not written, whatever its group read.
            Set<String> live = live(c);
            for (String[] g : STREAMS.values()) for (String k : g) if (!live.contains(k)) row.remove(k);
            if (row.size() <= 1) return row; // nothing but the time
            HaleySensorStore.Row r = rowOf(new JSONObject(HaleyGatt.forStore(c,row)), token);
            r.elapsed = SystemClock.elapsedRealtime();
            r.boot = bootCount(c);
            List<HaleySensorStore.Row> one = new ArrayList<>();
            one.add(r);
            s.append(one);
            upkeep(c, s, r.t);
            return row;
        } catch (GeneralSecurityException | org.json.JSONException e) {
            throw new IOException("sealing failed", e);
        }
    }

    /** Once a day: summaries rolled up, raw rows past their keep thinned, expired holds destroyed. */
    private static void upkeep(Context c, HaleySensorStore s, long now) throws IOException, GeneralSecurityException {
        SharedPreferences seen = seen(c);
        if (now - seen.getLong("upkeep", 0) < 20 * 60 * 60 * 1000L) return;
        s.expireHolds(now - HOLD_MS);
        s.upkeep(now, KEEP);
        seen.edit().putLong("upkeep", now).apply();
    }

    /** The day files, for moving to another copy of Haley (HaleyMove). */
    public static File[] days(Context c) {
        File[] days = dir(c).listFiles((d, n) -> n.endsWith(".rec"));
        return days == null ? new File[0] : days;
    }

    /** One day as plain lines, in memory only: it is sealed again for the file it goes into. */
    public static byte[] opened(File day) throws IOException, java.security.GeneralSecurityException {
        SealedMemoryStore.Aead key = aead();
        java.io.ByteArrayOutputStream out = new java.io.ByteArrayOutputStream();
        try (BufferedReader in = new BufferedReader(new FileReader(day))) {
            for (String line; (line = in.readLine()) != null; ) {
                try {
                    out.write(key.open(Base64.decode(line, Base64.NO_WRAP), AAD));
                    out.write('\n');
                } catch (java.security.GeneralSecurityException | IllegalArgumentException torn) { /* skipped, as in query */ }
            }
        }
        return out.toByteArray();
    }

    /** The same lines sealed with this copy's own key. */
    public static byte[] sealed(byte[] lines) throws java.security.GeneralSecurityException {
        SealedMemoryStore.Aead key = aead();
        StringBuilder out = new StringBuilder();
        for (String line : new String(lines, StandardCharsets.UTF_8).split("\n")) {
            if (!line.isEmpty()) out.append(Base64.encodeToString(key.seal(line.getBytes(StandardCharsets.UTF_8), AAD), Base64.NO_WRAP)).append('\n');
        }
        return out.toString().getBytes(StandardCharsets.US_ASCII);
    }

    private static Set<String> streams(List<?> names) {
        if (names == null || names.isEmpty()) return null;
        Set<String> out = new HashSet<>();
        for (Object n : names) out.add(String.valueOf(n));
        return out;
    }

    // Resolve once per query so changing sources cannot combine two devices.
    private static Map<String,String> selectedStreams(Context c, List<?> names) {
        Set<String> wanted = streams(names);
        if (wanted == null) return null;
        Map<String,String> aliases = new HashMap<>();
        for (String k : wanted) aliases.put(k.startsWith("gatt_") ? HaleyGatt.stream(c,k) : k,k);
        return aliases;
    }

    /** Rows between [from] and [to] (epoch ms), oldest first; past [limit], the newest are the ones kept. */
    static List<Map<String, Object>> query(Context c, List<?> names, long from, long to, int limit) throws IOException, GeneralSecurityException {
        List<Map<String, Object>> out = new ArrayList<>();
        HaleySensorStore s = store(c);
        if (s.stale()) return out;
        Map<String,String> aliases = selectedStreams(c,names);
        for (HaleySensorStore.Row r : s.rows(aliases == null ? null : aliases.keySet(), from, to, limit)) {
            Map<String, Object> row = new HashMap<>();
            row.put("t", r.t);
            if (r.boot == -1) row.put("earlier", true);
            for (Map.Entry<String, String> v : r.values.entrySet()) {
                Double n = r.number(v.getKey());
                row.put(aliases == null ? v.getKey() : aliases.get(v.getKey()), n == null ? v.getValue() : (Object) n);
            }
            out.add(row);
        }
        return out;
    }

    /** Any span at any width, answered from raw rows where they are kept and from summaries where they are not. */
    static Map<String, Object> buckets(Context c, List<?> names, long from, long to, long width) throws IOException, GeneralSecurityException {
        return buckets(c, names, from, to, width, false);
    }

    static Map<String, Object> buckets(Context c, List<?> names, long from, long to, long width, boolean exact) throws IOException, GeneralSecurityException {
        return buckets(c, names, from, to, width, exact, null);
    }

    private static final class ExportSourceChanged extends IOException { }

    static Map<String, Object> buckets(Context c, List<?> names, long from, long to, long width, boolean exact,
                                       String expectedSource) throws IOException, GeneralSecurityException {
        return buckets(c, names, from, to, width, exact, expectedSource, null, null);
    }

    private static Map<String, Object> buckets(Context c, List<?> names, long from, long to, long width,
                                                boolean exact, String expectedSource, Map<?, ?> expectedSources, Long chartOrigin)
            throws IOException, GeneralSecurityException {
        Map<String, Object> out = new HashMap<>();
        HaleySensorStore s = store(c);
        if (s.stale()) return out;
        Map<String,String> aliases;
        String paired = null;
        String alias = null;
        final Set<String> combinedKeys = expectedSources == null ? null : streams(names);
        if (expectedSources != null) {
            if (exact || expectedSource != null) throw new ExportSourceChanged();
            aliases = HaleySensorExportSource.combined(combinedKeys, expectedSources,
                    (key, source) -> HaleyGatt.exportStream(c, key, source));
            if (aliases == null) throw new ExportSourceChanged();
        } else if (exact) {
            final Set<String> keys = streams(names);
            if (keys == null || keys.size() != 1) throw new IllegalArgumentException("Choose one sensor for export");
            final String key = keys.iterator().next();
            if (key.startsWith("gatt_")) {
                paired = key;
                alias = HaleyGatt.exportStream(c, key, expectedSource);
                if (alias == null) throw new ExportSourceChanged();
                aliases = Map.of(alias, key);
            } else aliases = Map.of(key, key);
        } else {
            aliases = selectedStreams(c,names);
        }
        for (Map.Entry<String, List<HaleySensorStore.Bucket>> e : s.query(aliases == null ? null : aliases.keySet(), from, to, width, exact, chartOrigin).entrySet()) {
            List<Map<String, Object>> list = new ArrayList<>();
            for (HaleySensorStore.Bucket b : e.getValue()) {
                Map<String, Object> m = new HashMap<>();
                m.put("start", b.start);
                m.put("n", b.n);
                if (b.n > 0) {
                    m.put("min", b.min);
                    m.put("max", b.max);
                    m.put("mean", b.mean());
                    m.put("first", b.first);
                    m.put("last", b.last);
                    m.put("sum", b.sum);
                    m.put("inc", b.inc);
                    double d = b.direction();
                    if (!Double.isNaN(d)) m.put("direction", d);
                }
                if (b.coarse) m.put("coarse", true);
                list.add(m);
            }
            out.put(aliases == null ? e.getKey() : aliases.get(e.getKey()), list);
        }
        if (expectedSources != null && !aliases.equals(HaleySensorExportSource.combined(combinedKeys,
                expectedSources, (key, source) -> HaleyGatt.exportStream(c, key, source)))) {
            throw new ExportSourceChanged();
        }
        if (paired != null && !alias.equals(HaleyGatt.exportStream(c, paired, expectedSource))) {
            throw new ExportSourceChanged();
        }
        return out;
    }

    static boolean sensorMutationUnlocked(android.app.KeyguardManager guard) {
        return guard != null && HaleySensorResetFence.mutationAllowed(
                guard.isDeviceLocked(), guard.isKeyguardLocked());
    }

    /** Deletes the whole record for good: store, key and any day file of the earlier record. */
    static synchronized Integer forget(Context c) throws IOException, GeneralSecurityException {
        android.app.KeyguardManager guard = c.getSystemService(android.app.KeyguardManager.class);
        if (!sensorMutationUnlocked(guard)) return null;
        int n = 0;
        File folder = new File(c.getFilesDir(), "sensor-store");
        try {
            n = store(c).rawDays().size();
        } catch (IOException | GeneralSecurityException | RuntimeException unreadable) {
            // Counting is optional; the durable erase marker is not.
        }
        if (!sensorMutationUnlocked(guard)) return null;
        // Use the live object when available so its writers close after the marker commits.
        // If the marker fails, let the bridge report failure instead of wiping without it.
        HaleySensorStore target = store == null ? at(c, folder) : store;
        synchronized (target) {
            if (!sensorMutationUnlocked(guard)) return null;
            target.forgetAll(System.currentTimeMillis());
        }
        store = null;
        sourceEpoch.invalidate();
        sourceEpoch = new HaleySensorStore.Source();
        File[] days = dir(c).listFiles();
        if (days != null) for (File f : days) if (f.delete()) n++;
        HaleySensorLive.historyChanged("*");
        return n;
    }

    static Map<String, Object> status(Context c) {
        Map<String, Object> s = new HashMap<>();
        for (String g : GROUPS) s.put(g, on(c, g));
        s.put("fallFailure", c.getSharedPreferences("haley_sensor_alerts",0).getString("fallFailure",""));
        s.put("soundListening", HaleySoundEvents.listening());
        File[] days = dir(c).listFiles((d, n) -> n.endsWith(".rec"));
        File[] kept = new File(new File(c.getFilesDir(), "sensor-store"), "raw").listFiles((d, n) -> n.endsWith(".chk"));
        s.put("days", (days == null ? 0 : days.length) + (kept == null ? 0 : kept.length));
        synchronized (HaleySensorRecord.class) {
            // An older copy of the record was put in place of a newer one; nothing is read from it until the owner says so.
            s.put("older", store != null && store.stale());
        }
        s.put("paused", paused(c));
        s.put("stepsGranted", Build.VERSION.SDK_INT < 29
                || c.checkSelfPermission(Manifest.permission.ACTIVITY_RECOGNITION) == PackageManager.PERMISSION_GRANTED);
        s.put("backgroundLocationGranted", Build.VERSION.SDK_INT < 29
                || c.checkSelfPermission(Manifest.permission.ACCESS_BACKGROUND_LOCATION) == PackageManager.PERMISSION_GRANTED);
        s.put("uwbAvailable", c.getPackageManager().hasSystemFeature("android.hardware.uwb"));
        s.put("locationGranted", c.checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED);
        return s;
    }

    /**
     * haley/sensor_record: "arm" (after a switch changes), "status", "capabilities" {needs}, "sensors" (all this phone lists), "alerts"/"setAlerts" {list} (HaleySensorAlerts), "query" {streams, from, to, limit},
     * "buckets" {streams, from, to, bucketMs}, "sampleNow" (one round now, written like any other),
     * "delete" {streams, from, to} (held for undo; answers the number "undo" takes), "undo" {generation},
     * "forget" (everything, for good; the owner's yes was asked first), "acceptOlder", and the sealed
     * small things "blob" {name} and "setBlob" {name, text} (named places, calibration), and
     * "claimBlob" {name, text}: true only for a mark later than the one stored (ordered marks).
     */
    public static void register(Context context, io.flutter.plugin.common.BinaryMessenger messenger) {
        final Context c = context.getApplicationContext();
        final android.os.Handler main = new android.os.Handler(android.os.Looper.getMainLooper());
        // One ticket per measurement on this engine. Stopping the camera
        // after a successful estimate must not issue a new ticket at Save.
        final class PulseSession {
            long serial, startedAt;
            HaleySensorStore.Capture capture;
        }
        final PulseSession pulse = new PulseSession();
        if(context instanceof android.app.Activity) {
            new io.flutter.plugin.common.EventChannel(messenger,"haley/pulse").setStreamHandler(
                new io.flutter.plugin.common.EventChannel.StreamHandler(){
                    Runnable stop;
                    public void onListen(Object args,io.flutter.plugin.common.EventChannel.EventSink events) {
                        onCancel(null);
                        if (!live(c).contains("camera_bpm")) {
                            events.error("off", "Enable the camera pulse sensor first.", null);
                            return;
                        }
                        if (!HaleySensorStreams.granted(c, android.Manifest.permission.CAMERA)) {
                            events.error("permission", "Allow the camera in Permissions to try again.", null);
                            return;
                        }
                        try {
                            pulse.startedAt = HaleySensorLive.observationTime();
                            pulse.capture = beginReading();
                            events.success(++pulse.serial);
                            java.util.function.Consumer<Object> send=events::success;
                            stop=(Runnable)Class.forName("com.local.haley.agent.camera.HaleyPulse")
                                .getMethod("open",android.app.Activity.class,java.util.function.Consumer.class)
                                .invoke(null,context,send);
                        } catch(Exception | LinkageError unavailable){
                            events.error("camera","Camera pulse is unavailable in this build.",null);
                        }
                    }
                    public void onCancel(Object args){if(stop!=null) stop.run(); stop=null;}
                });
        }
        new io.flutter.plugin.common.MethodChannel(messenger, "haley/sensor_record").setMethodCallHandler((call, result) -> {
            switch (call.method) {
                case "needsSensorConnect": result.success(android.os.Build.VERSION.SDK_INT>=31 &&
                    !HaleySensorStreams.granted(c,android.Manifest.permission.BLUETOOTH_CONNECT)); return;
                case "pairedHashes": {
                    if (!live(c).contains("ble_fp")) { result.success(null); return; }
                    result.success(HaleySensorStreams.bondedHashes(c)); return;
                }
                case "pairedSensors": result.success(HaleyGatt.devices(c)); return;
                case "selectedSensor": result.success(HaleyGatt.selected(c,call.argument("key"))); return;
                case "chooseSensor": result.success(HaleyGatt.choose(c,call.argument("key"),call.argument("address"),call.argument("expected"))); return;
                case "canTagSounds": result.success(HaleySoundEvents.available(c) && HaleySoundEvents.permitted(c)); return;
                case "allowUwb": {
                    if (!(context instanceof android.app.Activity activity) || Build.VERSION.SDK_INT < 31 ||
                            !c.getPackageManager().hasSystemFeature("android.hardware.uwb")) {
                        result.success("UWB is unavailable here."); return;
                    }
                    if (!live(c).contains("uwb_ready")) {
                        result.success("Turn on UWB recording and readiness first."); return;
                    }
                    if (Build.VERSION.SDK_INT < 36) {
                        result.success("Android 16 or newer is needed to check whether UWB is on."); return;
                    }
                    // Android 16's ranging API asks for RANGING; UWB_RANGING stays for ranging itself.
                    if (c.checkSelfPermission("android.permission.RANGING") != PackageManager.PERMISSION_GRANTED) {
                        activity.requestPermissions(new String[]{"android.permission.RANGING", "android.permission.UWB_RANGING"},46220);
                        result.success("Allow Nearby devices to check UWB on the next sample."); return;
                    }
                    result.success("Access granted. Readiness is checked on the next sample."); return;
                }
                case "resetStepCounter": {
                    new Thread(() -> {
                        try {
                            final boolean reset = "restarted".equals(restartReading(c, "steps_total", "", false));
                            main.post(() -> result.success(reset));
                        } catch (RuntimeException | IOException | GeneralSecurityException failed) {
                            main.post(() -> result.success(false));
                        }
                    }, "haley-reset-steps").start();
                    return;
                }
                case "importSteps": HaleyConnectedReadings.steps(context,result); return;
                case "keepPulse": {
                    Number n=call.argument("bpm");
                    if(n==null || !(context instanceof android.app.Activity) || !live(c).contains("camera_bpm")
                        || n.intValue()<40 || n.intValue()>200) {result.success(false);return;}
                    Number serial = call.argument("session");
                    if (serial == null || serial.longValue() != pulse.serial || pulse.capture == null) {
                        HaleyDiagnosticsBridge.line(c, "pulse phase=saveSessionExpired");
                        result.success(false);
                        return;
                    }
                    saveReading(c, "camera_bpm", n, pulse.capture, pulse.startedAt, result);
                    return;
                }
                case "arm": arm(c); result.success(anyOn(c)); return;
                case "capabilities": result.success(capabilities(c, call.<List<?>>argument("needs"))); return;
                case "status": result.success(status(c)); return;
                case "sensors": result.success(sensors(c)); return;
                case "alerts": result.success(HaleySensorAlerts.list(c)); return;
                case "mayAlert": result.success(HaleySensorAlerts.mayShow(c)); return;
                case "fallStatus": result.success(HaleyContextWatch.fallReady(c)); return;
                case "fallOk": result.success(HaleyContextWatch.fallOk(null)); return;
                case "fallHelp": {
                    new Thread(() -> {
                        boolean submitted = HaleyContextWatch.fallHelp(null);
                        main.post(() -> result.success(submitted));
                    }, "haley-fall-help").start();
                    return;
                }
                case "fallConfigure": {
                    boolean enable = Boolean.TRUE.equals(call.argument("enable"));
                    String name = call.argument("name"), phone = call.argument("number");
                    new Thread(() -> {
                        String reason = HaleyContextWatch.configureFall(c,enable,name,phone);
                        main.post(() -> result.success(reason == null ? "saved" : reason));
                    }, "haley-fall-config").start();
                    return;
                }
                case "setAlerts": {
                    List<?> all = call.argument("list");
                    boolean saved = all != null && HaleySensorAlerts.save(c, all);
                    if (saved) { HaleyContextWatch.alerts(c); arm(c); }
                    result.success(saved);
                    return;
                }
                case "restartSensorReading": {
                    final String key = call.argument("key"), source = call.argument("source");
                    final Boolean erase = call.argument("erase");
                    if (erase == null) { result.success("unknown"); return; }
                    new Thread(() -> {
                        String out;
                        try { out = restartReading(c, key, source, erase); }
                        catch (Exception | LinkageError failed) { out = "failed"; }
                        final String done = out;
                        main.post(() -> result.success(done));
                    }, "haley-sensor-restart").start();
                    return;
                }
                case "query":
                case "buckets":
                case "sampleNow":
                case "delete":
                case "undo":
                case "acceptOlder":
                case "blob":
                case "setBlob":
                case "claimBlob":
                case "forget": {
                    final String m = call.method;
                    final Number from = call.argument("from"), to = call.argument("to"), limit = call.argument("limit"),
                            width = call.argument("bucketMs"), generation = call.argument("generation");
                    final List<?> names = call.argument("streams");
                    final boolean exact = Boolean.TRUE.equals(call.argument("exact"));
                    final Number origin = call.argument("chartOrigin");
                    final String expectedSource = call.argument("expectedSource");
                    final Map<?, ?> expectedSources = call.argument("expectedSources");
                    final String name = call.argument("name"), text = call.argument("text");
                    final long requestedAt = HaleySensorLive.observationTime();
                    new Thread(() -> {
                        Object out;
                        try {
                            long a = from == null ? 0 : from.longValue(), b = to == null ? Long.MAX_VALUE : to.longValue();
                            if (m.equals("query")) {
                                out = query(c, names, a, b, limit == null ? 5000 : Math.max(1, Math.min(20000, limit.intValue())));
                            } else if (m.equals("buckets")) {
                                out = buckets(c, names, a, b, width == null ? EVERY_MS : width.longValue(),
                                        exact, expectedSource, expectedSources,
                                        origin == null ? null : origin.longValue());
                            } else if (m.equals("sampleNow")) {
                                out = anyOn(c) && !paused(c) ? round(c) : new HashMap<String, Object>();
                            } else if (m.equals("delete")) {
                                Set<String> requested = streams(names);
                                HaleySensorStore s = store(c);
                                out = s.delete(HaleyGatt.includingPast(c, requested), a, b, true, System.currentTimeMillis());
                                try { scrubSensorFindings(s); }
                                catch (IOException | GeneralSecurityException unavailable) {
                                    // The committed deletion still gates the read and write paths.
                                }
                                if (requested == null) HaleySensorLive.historyChanged("*");
                                else for (String key : requested) HaleySensorLive.historyChanged(key);
                            } else if (m.equals("undo")) {
                                out = generation != null && store(c).undo(generation.longValue());
                            } else if (m.equals("acceptOlder")) {
                                store(c).acceptStale();
                                out = true;
                            } else if (m.equals("blob")) {
                                HaleySensorStore s = store(c);
                                synchronized (s) {
                                    byte[] kept = name == null || !name.matches("[a-z_]{1,32}") ? null : s.getBlob(name);
                                    if (SENSOR_FINDINGS.equals(name)) kept = filterSensorFindings(s, kept);
                                    out = kept == null ? null : new String(kept, StandardCharsets.UTF_8);
                                }
                            } else if (m.equals("setBlob")) {
                                if (name == null || !name.matches("[a-z_]{1,32}")) throw new IOException("name");
                                HaleySensorStore s = store(c);
                                synchronized (s) {
                                    byte[] data = text == null ? null : text.getBytes(StandardCharsets.UTF_8);
                                    if (SENSOR_FINDINGS.equals(name)) data = filterSensorFindings(s, data);
                                    s.putBlob(name, data);
                                }
                                if ("places".equals(name)) HaleyPlaceReminder.placesChanged(c);
                                out = true;
                            } else if (m.equals("claimBlob")) {
                                // One winner for a mark such as today's date: the app and the wake card
                                // share this store, so only the first to claim it gets true.
                                if (name == null || !name.matches("[a-z_]{1,32}") || text == null) throw new IOException("name");
                                HaleySensorStore s = store(c);
                                synchronized (s) {
                                    byte[] kept = s.getBlob(name);
                                    byte[] mark = text.getBytes(StandardCharsets.UTF_8);
                                    // Marks only move forward (dates "YYYY-MM-DD"): the same or an
                                    // older one loses, so A, B, A cannot claim A twice.
                                    if (kept != null && new String(kept, StandardCharsets.UTF_8).compareTo(text) >= 0) out = false;
                                    else {
                                        s.putBlob(name, mark);
                                        out = true;
                                    }
                                }
                            } else {
                                out = forget(c);
                            }
                        } catch (ExportSourceChanged changed) {
                            main.post(() -> result.error("SENSOR_SOURCE_CHANGED", "The Bluetooth sensor selection changed.", null));
                            return;
                        } catch (Exception | LinkageError e) {
                            out = null;
                        }
                        final Object done = out;
                        main.post(() -> {
                            if (("sampleNow".equals(m) || "buckets".equals(m)) && done instanceof Map) {
                                result.success(HaleySensorLive.currentColumns((Map<?, ?>) done, requestedAt));
                            } else if ("query".equals(m) && done instanceof List) {
                                List<Map<String, Object>> fresh = new ArrayList<>();
                                for (Object row : (List<?>) done) {
                                    if (!(row instanceof Map)) continue;
                                    Map<String, Object> cells = HaleySensorLive.currentColumns((Map<?, ?>) row, requestedAt);
                                    if (cells.keySet().stream().anyMatch(k -> !k.equals("t") && !k.equals("earlier"))) fresh.add(cells);
                                }
                                result.success(fresh);
                            } else result.success(done);
                        });
                    }, "haley-sensor-query").start();
                    return;
                }
                default: result.notImplemented();
            }
        });
    }

    /** Restart Haley's own reading session, not the OS or another app's data. */
    private static synchronized String restartReading(Context c, String key, String source, boolean erase)
            throws IOException, GeneralSecurityException {
        if (key == null) return "unknown";
        android.app.KeyguardManager guard = c.getSystemService(android.app.KeyguardManager.class);
        if (!sensorMutationUnlocked(guard)) return "locked";
        if (key.matches("sensor:[0-9]{1,9}")) {
            android.hardware.SensorManager sm = c.getSystemService(android.hardware.SensorManager.class);
            android.hardware.Sensor part = sm == null ? null : sm.getDefaultSensor(HaleySensorLive.typeOf(key));
            if (part == null || part.getReportingMode() >= android.hardware.Sensor.REPORTING_MODE_ONE_SHOT) return "unknown";
            if (!sensorMutationUnlocked(guard)) return "locked";
            HaleySensorLive.restart(key);
            HaleyContextWatch.resetReading(c, key);
            return "restarted_live_only";
        }
        if (STREAMS.values().stream().noneMatch(keys -> java.util.Arrays.asList(keys).contains(key))) {
            return "unknown";
        }
        Set<String> scope = new HashSet<>();
        if (key.startsWith("gatt_")) {
            if (source == null || !source.equals(HaleyGatt.selected(c, key))) return "changed";
            final String stored = HaleyGatt.streamFor(c, key, source);
            if (!source.isEmpty() && stored.equals(key)) return "failed";
            scope.add(stored);
        } else {
            scope.add(key);
            if ("lat".equals(key) || "lon".equals(key)) {
                scope.add("lat");
                scope.add("lon");
            }
        }
        return HaleySensorResetFence.afterPreparation(() -> sensorMutationUnlocked(guard),
                key.startsWith("gatt_") ? () -> HaleyGatt.selected(c, key) : null,
                source, () -> store(c),
                s -> restartPrepared(c, key, source, erase, scope, s, guard));
    }

    private static String restartPrepared(Context c, String key, String source, boolean erase,
            Set<String> scope, HaleySensorStore s, android.app.KeyguardManager guard)
            throws IOException, GeneralSecurityException {
        if (!sensorMutationUnlocked(guard)) return "locked";
        HaleySensorLive.beginReset(key);
        HaleyContextWatch.resetReading(c, key);
        if ("lat".equals(key) || "lon".equals(key)) {
            HaleySensorLive.beginReset("lat");
            HaleySensorLive.beginReset("lon");
            if ("lat".equals(key)) HaleyContextWatch.resetReading(c, "lon");
            else HaleyContextWatch.resetReading(c, "lat");
        }
        if (erase) {
            synchronized (s) {
                if (!sensorMutationUnlocked(guard)) return "locked";
                s.forgetStreams(scope, System.currentTimeMillis());
                scrubSensorFindings(s);
            }
        } else s.close(scope);
        boolean enabled = live(c).contains(key);
        boolean counterReset = false;
        if ("steps_total".equals(key)) {
            if (enabled) counterReset = HaleySteps.resetLive(c, erase ? s : null);
            else if (erase && sensorMutationUnlocked(guard)) isolatedStepHistory(s, HaleySteps.pausedOrigin(c));
        }
        if (key.startsWith("gatt_")) HaleyGatt.restart(c, key, source);
        if ("lat".equals(key) || "lon".equals(key)) {
            HaleySensorLive.restart("lat", false, erase);
            HaleySensorLive.restart("lon", false, erase);
        } else HaleySensorLive.restart(key, counterReset, erase);
        if (!enabled) return erase ? "erased_paused" : "paused";
        if ("steps_total".equals(key) && !counterReset) return erase ? "erased_no_baseline" : "no_baseline";
        return erase ? "erased" : "restarted";
    }

    /** The 15-minute round: reads off the main thread, then writes. */
    public static final class Tick extends BroadcastReceiver {
        @Override public void onReceive(Context context, Intent intent) {
            Context c = context.getApplicationContext();
            String action = intent == null ? null : intent.getAction();
            // A restart or an update clears AlarmManager: arm the round again, nothing read now.
            if (!anyOn(c) && !HaleySensorAlerts.any(c) || Intent.ACTION_BOOT_COMPLETED.equals(action) || Intent.ACTION_MY_PACKAGE_REPLACED.equals(action)) {
                arm(c);
                return;
            }
            PendingResult done = goAsync();
            new Thread(() -> {
                try {
                    // Paused or with nothing recorded, only the owner's alerts are looked at; the
                    // repeat is kept, so recording picks up by itself when the pause ends.
                    if (paused(c) || !anyOn(c)) HaleyContextWatch.round(c, new HashMap<>());
                    else round(c);
                } catch (Exception | LinkageError e) {
                    try { HaleyDiagnostics.init(c); HaleyDiagnostics.line("sensor record round failed: " + e.getClass().getSimpleName()); }
                    catch (RuntimeException ignored) { }
                } finally {
                    done.finish();
                }
            }, "haley-sensor-record").start();
        }
    }

    // Share lock order with drop/forget and the selective restart path.
    // Recheck identity under the lock as well as the per-stream generation
    // inside append. A replaced store may point at the same directory.
    private static synchronized boolean appendCaptured(HaleySensorStore expected, HaleySensorStore.Row row)
            throws IOException, GeneralSecurityException {
        return store == expected && expected.append(java.util.Collections.singletonList(row)) == 1;
    }

    private static synchronized boolean currentEvent(Context c, String key, HaleySensorStore expected, long token) {
        return store == expected && expected.accepts(key, token) && live(c).contains(key);
    }

    static boolean sound(Context c, String key, HaleySensorStore expected, long token) {
        try {
            HaleySensorStore s = store(c);
            if (s != expected) return false;
            HaleySensorStore.Row r = rowOf(new JSONObject().put("t", System.currentTimeMillis()).put(key, 1), token);
            r.elapsed = SystemClock.elapsedRealtime();
            r.boot = bootCount(c);
            if (live(c).contains(key) && appendCaptured(s, r)) {
                HaleyContextWatch.soundEvent(c, key, () -> currentEvent(c, key, s, token));
                return true;
            }
        } catch (Exception unavailable) { android.util.Log.w("Haley", "Sound event could not be recorded"); }
        return false;
    }

    static void saveReading(Context c, String key, Number n, HaleySensorStore.Capture capture, long requestedAt, io.flutter.plugin.common.MethodChannel.Result result) {

        new Thread(()->{
            boolean saved=false;
            try {
                HaleySensorStore s=store(c);
                long token=capture.token(s);
                JSONObject data=new JSONObject().put("t",System.currentTimeMillis()).put(key,n.longValue());
                HaleySensorStore.Row r=rowOf(data,token);
                r.elapsed=SystemClock.elapsedRealtime();r.boot=bootCount(c);
                if(live(c).contains(key)){
                    saved=appendCaptured(s, r);
                    if(saved) HaleyContextWatch.level(key,n.longValue(),requestedAt);
                }
            } catch(Exception unavailable){ /* report failed save */ }
            boolean ok=saved;
            new android.os.Handler(android.os.Looper.getMainLooper()).post(() -> result.success(key.equals("camera_bpm") ? (Object)ok : ok ? "Saved " + n + " steps today." : "Could not save. Check sensor settings."));
        },"haley-reading-save").start();
    }
}
