package com.local.haley.agent;

import android.Manifest;
import android.bluetooth.BluetoothAdapter;
import android.bluetooth.BluetoothManager;
import android.bluetooth.le.BluetoothLeScanner;
import android.bluetooth.le.ScanCallback;
import android.bluetooth.le.ScanResult;
import android.bluetooth.le.ScanSettings;
import android.content.Context;
import android.content.SharedPreferences;
import android.content.pm.PackageManager;
import android.hardware.Sensor;
import android.hardware.SensorEvent;
import android.hardware.SensorEventListener;
import android.hardware.SensorManager;
import android.location.Location;
import android.location.LocationManager;
import android.net.wifi.WifiInfo;
import android.net.wifi.WifiManager;
import android.net.wifi.rtt.RangingRequest;
import android.net.wifi.rtt.RangingResult;
import android.net.wifi.rtt.RangingResultCallback;
import android.net.wifi.rtt.WifiRttManager;
import android.os.Build;
import android.os.CancellationSignal;
import android.os.Handler;
import android.os.HandlerThread;
import android.os.SystemClock;

import org.json.JSONArray;

import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.SecureRandom;
import java.util.ArrayList;
import java.util.Collections;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.function.Consumer;

/**
 * The sensor record's streams beyond single readings (Stage 5, owner Dec 9 "work in as much
 * capability as possible"): motion over a short window, nearby Wi-Fi and Bluetooth signal strength
 * (room fingerprints and presence), Wi-Fi RTT distance to routers that answer it, whether the
 * phone has UWB, and a fresh location fix. Each is read only for a group the owner switched on and
 * only with its Android grant; anything the phone will not give is left out. Device addresses are
 * never kept: each is a salted hash that only this install can match again.
 */
final class HaleySensorStreams {
    private HaleySensorStreams() {}

    static boolean granted(Context c, String permission) {
        return c.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED;
    }

    // ---- motion ---------------------------------------------------------------------------

    /** Two seconds of the accelerometer, heading and proximity: movement level, heading, near. */
    static void motion(Context c, Map<String, Object> row) {
        SensorManager sm = c.getSystemService(SensorManager.class);
        if (sm == null) return;
        Sensor accel = sm.getDefaultSensor(Sensor.TYPE_ACCELEROMETER);
        Sensor rot = sm.getDefaultSensor(Sensor.TYPE_ROTATION_VECTOR);
        Sensor prox = sm.getDefaultSensor(Sensor.TYPE_PROXIMITY);
        Sensor field = sm.getDefaultSensor(Sensor.TYPE_MAGNETIC_FIELD);
        Sensor gyro = sm.getDefaultSensor(Sensor.TYPE_GYROSCOPE);
        if (accel == null && rot == null && prox == null && field == null && gyro == null) return;
        final double[] sums = new double[4]; // field: sum, count; turning: sum, count
        final List<Double> mags = new ArrayList<>(), pickupMags = new ArrayList<>();
        final float[] heading = {Float.NaN};
        final float[] near = {Float.NaN};
        HandlerThread t = new HandlerThread("haley-sensor-motion");
        t.start();
        SensorEventListener l = new SensorEventListener() {
            @Override public void onSensorChanged(SensorEvent e) {
                synchronized (mags) {
                    int type = e.sensor.getType();
                    if (type == Sensor.TYPE_ACCELEROMETER) {
                        double magnitude = Math.sqrt(e.values[0] * e.values[0] + e.values[1] * e.values[1] + e.values[2] * e.values[2]);
                        if (HaleySensorLive.accepts("movement_ms2", e.timestamp)) mags.add(magnitude);
                        if (HaleySensorLive.accepts("pickups", e.timestamp)) pickupMags.add(magnitude);
                    } else if (type == Sensor.TYPE_ROTATION_VECTOR && HaleySensorLive.accepts("heading_deg", e.timestamp)) {
                        float[] m = new float[9], o = new float[3];
                        SensorManager.getRotationMatrixFromVector(m, e.values);
                        SensorManager.getOrientation(m, o);
                        heading[0] = (float) ((Math.toDegrees(o[0]) + 360) % 360);
                    } else if (type == Sensor.TYPE_PROXIMITY && HaleySensorLive.accepts("near", e.timestamp)) {
                        near[0] = e.values[0] < Math.min(5f, e.sensor.getMaximumRange()) ? 1f : 0f;
                    } else if (type == Sensor.TYPE_MAGNETIC_FIELD || type == Sensor.TYPE_GYROSCOPE) {
                        String stream = type == Sensor.TYPE_MAGNETIC_FIELD ? "magnetic_ut" : "turn_dps";
                        if (!HaleySensorLive.accepts(stream, e.timestamp)) return;
                        int at = type == Sensor.TYPE_MAGNETIC_FIELD ? 0 : 2;
                        sums[at] += HaleySensorLive.figures(type, e.values)[0];
                        sums[at + 1]++;
                    }
                }
            }
            @Override public void onAccuracyChanged(Sensor s, int a) { }
        };
        Handler h = new Handler(t.getLooper());
        try {
            if (accel != null) sm.registerListener(l, accel, SensorManager.SENSOR_DELAY_GAME, h);
            if (rot != null) sm.registerListener(l, rot, SensorManager.SENSOR_DELAY_UI, h);
            if (prox != null) sm.registerListener(l, prox, SensorManager.SENSOR_DELAY_NORMAL, h);
            if (field != null) sm.registerListener(l, field, SensorManager.SENSOR_DELAY_UI, h);
            if (gyro != null) sm.registerListener(l, gyro, SensorManager.SENSOR_DELAY_UI, h);
            SystemClock.sleep(2000);
        } finally {
            sm.unregisterListener(l);
            t.quitSafely();
        }
        synchronized (mags) {
            double[] window = new double[pickupMags.size()];
            for (int i = 0; i < window.length; i++) window[i] = pickupMags.get(i);
            int pickups = HaleySensorPickups.count(window);
            if (pickups > 0) row.put("pickups", (double) pickups);
            if (mags.size() >= 10) {
                double mean = 0;
                for (double m : mags) mean += m;
                mean /= mags.size();
                double var = 0;
                for (double m : mags) var += (m - mean) * (m - mean);
                row.put("movement_ms2", Math.sqrt(var / mags.size()));
            }
            if (!Float.isNaN(heading[0])) row.put("heading_deg", (double) heading[0]);
            if (!Float.isNaN(near[0])) row.put("near", (int) near[0]);
            if (sums[1] > 0) row.put("magnetic_ut", sums[0] / sums[1]);
            if (sums[3] > 0) row.put("turn_dps", sums[2] / sums[3]);
        }
    }

    // ---- the phone itself -------------------------------------------------------------------

    /** Power into (plus) or out of (minus) the battery, from its own voltage and current. */
    static Double watts(Map<String, Object> battery) {
        Object mv = battery.get("voltageMv"), ma = battery.get("currentMa"), charging = battery.get("isCharging");
        if (!(mv instanceof Number) || !(ma instanceof Number)) return null;
        double w = Math.abs(((Number) mv).doubleValue() * ((Number) ma).doubleValue() / 1e6);
        // Makers disagree on the sign of the current, so the direction is the charging state's.
        return Boolean.TRUE.equals(charging) ? w : -w;
    }

    static Integer screenOn(Context c) {
        android.os.PowerManager p = c.getSystemService(android.os.PowerManager.class);
        return p == null ? null : p.isInteractive() ? 1 : 0;
    }

    static Double freeGb(Context c) {
        try {
            return new android.os.StatFs(c.getFilesDir().getPath()).getAvailableBytes() / 1e9;
        } catch (IllegalArgumentException gone) {
            return null;
        }
    }

    // ---- nearby radios ----------------------------------------------------------------------

    private static boolean canScanWifi(Context c) {
        return granted(c, Manifest.permission.ACCESS_FINE_LOCATION)
                && (Build.VERSION.SDK_INT < 33 || granted(c, Manifest.permission.NEARBY_WIFI_DEVICES));
    }

    /**
     * Wi-Fi: the scan results Android already has (no new scan is forced; Android throttles them),
     * only from this round's quarter hour; the connected network's signal; RTT distance to routers
     * that answer 802.11mc ranging.
     */
    @SuppressWarnings("deprecation")
    static void wifi(Context c, Map<String, Object> row) {
        WifiManager wifi = c.getApplicationContext().getSystemService(WifiManager.class);
        if (wifi == null || !wifi.isWifiEnabled()) return;
        try {
            WifiInfo now = wifi.getConnectionInfo();
            if (now != null && now.getNetworkId() != -1 && now.getRssi() > -127) row.put("wifi_rssi", now.getRssi());
        } catch (SecurityException ignored) { }
        if (!canScanWifi(c)) return;
        List<android.net.wifi.ScanResult> seen;
        try {
            seen = wifi.getScanResults();
        } catch (SecurityException e) {
            return;
        }
        if (seen == null) return;
        long nowUs = SystemClock.elapsedRealtime() * 1000L;
        List<android.net.wifi.ScanResult> fresh = new ArrayList<>();
        for (android.net.wifi.ScanResult r : seen) {
            if (nowUs - r.timestamp < HaleySensorRecord.EVERY_MS * 1000L) fresh.add(r);
        }
        if (fresh.isEmpty()) return;
        fresh.sort((a, b) -> Integer.compare(b.level, a.level));
        List<android.net.wifi.ScanResult> forCount = afterWifiReset(fresh, "wifi_count");
        if (!forCount.isEmpty()) row.put("wifi_count", forCount.size());
        List<android.net.wifi.ScanResult> forBest = afterWifiReset(fresh, "wifi_best_dbm");
        if (!forBest.isEmpty()) row.put("wifi_best_dbm", forBest.get(0).level);
        List<android.net.wifi.ScanResult> forFingerprint = afterWifiReset(fresh, "wifi_fp");
        JSONArray fp = new JSONArray();
        for (int i = 0; i < Math.min(6, forFingerprint.size()); i++) {
            android.net.wifi.ScanResult r = forFingerprint.get(i);
            fp.put(hash(c, r.BSSID) + ":" + r.level);
        }
        if (!forFingerprint.isEmpty()) row.put("wifi_fp", fp.toString());
        rtt(c, fresh, afterWifiReset(fresh, "wifi_rtt_aps"), row);
    }

    private static List<android.net.wifi.ScanResult> afterWifiReset(
            List<android.net.wifi.ScanResult> seen, String stream) {
        List<android.net.wifi.ScanResult> ready = new ArrayList<>();
        for (android.net.wifi.ScanResult r : seen) {
            if (HaleySensorLive.accepts(stream, r.timestamp * 1_000L)) ready.add(r);
        }
        return ready;
    }

    private static void rtt(Context c, List<android.net.wifi.ScanResult> fresh,
                            List<android.net.wifi.ScanResult> forCount, Map<String, Object> row) {
        if (Build.VERSION.SDK_INT < 28 || !c.getPackageManager().hasSystemFeature(PackageManager.FEATURE_WIFI_RTT)) return;
        WifiRttManager rtt = c.getSystemService(WifiRttManager.class);
        if (rtt == null || !rtt.isAvailable()) return;
        RangingRequest.Builder b = new RangingRequest.Builder();
        int n = 0;
        for (android.net.wifi.ScanResult r : fresh) {
            if (n < RangingRequest.getMaxPeers() && r.is80211mcResponder()) {
                b.addAccessPoint(r);
                n++;
            }
        }
        if (!forCount.isEmpty()) {
            int count = 0;
            for (android.net.wifi.ScanResult r : forCount) {
                if (r.is80211mcResponder() && count < RangingRequest.getMaxPeers()) count++;
            }
            row.put("wifi_rtt_aps", count);
        }
        if (n == 0) return;
        final double[] nearest = {Double.NaN};
        CountDownLatch done = new CountDownLatch(1);
        HandlerThread t = new HandlerThread("haley-sensor-rtt");
        t.start();
        try {
            rtt.startRanging(b.build(), command -> new Handler(t.getLooper()).post(command), new RangingResultCallback() {
                @Override public void onRangingFailure(int code) { done.countDown(); }
                @Override public void onRangingResults(List<RangingResult> results) {
                    for (RangingResult r : results) {
                        if (r.getStatus() == RangingResult.STATUS_SUCCESS) {
                            double m = r.getDistanceMm() / 1000.0;
                            if (Double.isNaN(nearest[0]) || m < nearest[0]) nearest[0] = m;
                        }
                    }
                    done.countDown();
                }
            });
            done.await(5, TimeUnit.SECONDS);
        } catch (SecurityException | IllegalStateException | InterruptedException ignored) {
            // Background ranging refused or no location: the round goes on without it.
        } finally {
            t.quitSafely();
        }
        if (!Double.isNaN(nearest[0])) row.put("wifi_rtt_m", nearest[0]);
    }

    // Resolve at query time. No device identifiers are persisted here.
    static java.util.List<String> bondedHashes(Context c) {
        try {
            BluetoothManager manager = c.getSystemService(BluetoothManager.class);
            BluetoothAdapter adapter = manager == null ? null : manager.getAdapter();
            if (adapter == null || !adapter.isEnabled() || (Build.VERSION.SDK_INT >= 31
                    && !granted(c, Manifest.permission.BLUETOOTH_CONNECT))) return null;
            java.util.Set<android.bluetooth.BluetoothDevice> bonded = adapter.getBondedDevices();
            if (bonded == null) return null;
            java.util.List<String> hashes = new java.util.ArrayList<>();
            for (android.bluetooth.BluetoothDevice device : bonded) hashes.add(hash(c, device.getAddress()));
            return hashes;
        } catch (RuntimeException unavailable) { return null; }
    }

    /** Four seconds of Bluetooth LE advertising: how many devices, the strongest, a fingerprint. */
    static void bluetooth(Context c, Map<String, Object> row) {
        // Paired (bonded) devices are the owner's own: only their count is kept,
        // never a name or address (design 12).
        try {
            BluetoothManager bm0 = c.getSystemService(BluetoothManager.class);
            BluetoothAdapter ad0 = bm0 == null ? null : bm0.getAdapter();
            if (ad0 != null && (Build.VERSION.SDK_INT < 31 || granted(c, Manifest.permission.BLUETOOTH_CONNECT))) {
                java.util.Set<android.bluetooth.BluetoothDevice> bonded = ad0.getBondedDevices();
                if (bonded != null) row.put("ble_paired", (double) bonded.size());
            }
        } catch (SecurityException ignored) { }
        final Map<String, Map<String, Integer>> byStream = new HashMap<>();
        for (String k : new String[]{"ble_count", "ble_best_dbm", "ble_fp"}) byStream.put(k, new HashMap<>());
        boolean heard = leScan(c, 4000, r -> {
            synchronized (byStream) {
                String address = r.getDevice().getAddress();
                long observed = r.getTimestampNanos();
                for (Map.Entry<String, Map<String, Integer>> metric : byStream.entrySet()) {
                    if (HaleySensorLive.accepts(metric.getKey(), observed)) {
                        metric.getValue().merge(address, r.getRssi(), Math::max);
                    }
                }
            }
        });
        if (!heard) return;
        synchronized (byStream) {
            row.put("ble_count", byStream.get("ble_count").size());
            Map<String, Integer> strongest = byStream.get("ble_best_dbm");
            if (!strongest.isEmpty()) row.put("ble_best_dbm", Collections.max(strongest.values()));
            List<Map.Entry<String, Integer>> list = new ArrayList<>(byStream.get("ble_fp").entrySet());
            list.sort((a, b) -> Integer.compare(b.getValue(), a.getValue()));
            JSONArray fp = new JSONArray();
            for (int i = 0; i < Math.min(6, list.size()); i++) fp.put(hash(c, list.get(i).getKey()) + ":" + list.get(i).getValue());
            if (!list.isEmpty()) row.put("ble_fp", fp.toString());
        }
    }

    /** Listens to Bluetooth LE for a while; the one scanner, also for HaleyNearby. False when it may not or cannot. */
    static boolean leScan(Context c, long ms, Consumer<ScanResult> each) {
        if (Build.VERSION.SDK_INT >= 31 ? !granted(c, Manifest.permission.BLUETOOTH_SCAN)
                : !granted(c, Manifest.permission.ACCESS_FINE_LOCATION)) return false;
        BluetoothManager bm = c.getSystemService(BluetoothManager.class);
        BluetoothAdapter adapter = bm == null ? null : bm.getAdapter();
        if (adapter == null || !adapter.isEnabled()) return false;
        BluetoothLeScanner scanner = adapter.getBluetoothLeScanner();
        if (scanner == null) return false;
        ScanCallback cb = new ScanCallback() {
            @Override public void onScanResult(int type, ScanResult r) { each.accept(r); }
        };
        try {
            scanner.startScan(null, new ScanSettings.Builder().setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY).build(), cb);
            SystemClock.sleep(ms);
            scanner.stopScan(cb);
        } catch (SecurityException | IllegalStateException e) {
            return false;
        }
        return true;
    }

    /** UWB: whether the phone has it. Ranging needs a UWB tag or phone to range with (not built). */
    static void uwb(Context c, Map<String, Object> row) {
        if (HaleySensorRecord.live(c).contains("uwb_ready")) {
            Boolean ready = HaleyConnectedReadings.ready(c);
            if (ready != null) row.put("uwb_ready", ready ? 1 : 0);
        }
        row.put("uwb_available", c.getPackageManager().hasSystemFeature("android.hardware.uwb") ? 1 : 0);
    }

    // ---- place ------------------------------------------------------------------------------

    /** A fresh fix when no app made one this quarter hour (Android 11+, up to 20 seconds). */
    static Location currentFix(Context c) {
        if (Build.VERSION.SDK_INT < 30 || !granted(c, Manifest.permission.ACCESS_FINE_LOCATION)) return null;
        LocationManager places = c.getSystemService(LocationManager.class);
        if (places == null) return null;
        String provider = Build.VERSION.SDK_INT >= 31 && places.hasProvider(LocationManager.FUSED_PROVIDER)
                ? LocationManager.FUSED_PROVIDER
                : places.isProviderEnabled(LocationManager.GPS_PROVIDER) ? LocationManager.GPS_PROVIDER : LocationManager.NETWORK_PROVIDER;
        final Location[] got = {null};
        CountDownLatch done = new CountDownLatch(1);
        CancellationSignal stop = new CancellationSignal();
        HandlerThread t = new HandlerThread("haley-sensor-place");
        t.start();
        try {
            places.getCurrentLocation(provider, stop, command -> new Handler(t.getLooper()).post(command), l -> {
                got[0] = l;
                done.countDown();
            });
            if (!done.await(20, TimeUnit.SECONDS)) stop.cancel();
        } catch (SecurityException | IllegalArgumentException | InterruptedException ignored) {
            // No background location grant, or the provider is off: no fix this round.
        } finally {
            t.quitSafely();
        }
        return got[0];
    }

    // ---- private addresses ------------------------------------------------------------------

    static synchronized String hash(Context c, String address) {
        if (address == null) return "?";
        try {
            SharedPreferences p = c.getSharedPreferences("haley_sensor_record", Context.MODE_PRIVATE);
            String salt = p.getString("salt", null);
            if (salt == null) {
                byte[] b = new byte[16];
                new SecureRandom().nextBytes(b);
                StringBuilder s = new StringBuilder();
                for (byte x : b) s.append(String.format("%02x", x));
                salt = s.toString();
                p.edit().putString("salt", salt).apply();
            }
            byte[] d = MessageDigest.getInstance("SHA-256").digest((salt + address.toLowerCase()).getBytes(StandardCharsets.UTF_8));
            StringBuilder s = new StringBuilder();
            for (int i = 0; i < 4; i++) s.append(String.format("%02x", d[i]));
            return s.toString();
        } catch (Exception e) {
            return "?";
        }
    }
}
