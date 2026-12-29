package com.local.haley.agent;

import android.Manifest;
import android.app.KeyguardManager;
import android.content.Context;
import android.content.pm.PackageManager;
import android.location.Location;
import android.location.LocationListener;
import android.location.LocationManager;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import java.util.Map;
import io.flutter.plugin.common.MethodChannel;

/** A bounded owner-initiated GPS read. No coordinates cross the bridge or get stored. */
final class HaleyPhoneSpeed {
    private static final String KEY = "speed_ms";
    private static final long DEADLINE_MS = 8000L;
    private static Query running;

    private HaleyPhoneSpeed() { }

    // Channel handlers and GPS callbacks run on main.
    static void read(Context context, MethodChannel.Result result) {
        if (running != null) running.finish("stopped", null);
        Query query = new Query(context, result);
        String refusal = query.refusal();
        if (refusal != null) {
            result.success(Map.of("status", refusal));
            return;
        }
        running = query;
        query.begin();
    }

    private static final class Query implements LocationListener {
        final Context context;
        final MethodChannel.Result result;
        final KeyguardManager keyguard;
        final LocationManager location;
        final Handler main = new Handler(Looper.getMainLooper());
        final long raised = SystemClock.elapsedRealtimeNanos();
        final Runnable deadline = () -> finish("timeout", null);
        final Runnable check = this::checkAccess;
        boolean done;
        long measuredAt;

        Query(Context context, MethodChannel.Result result) {
            this.context = context;
            this.result = result;
            keyguard = context.getSystemService(KeyguardManager.class);
            location = context.getSystemService(LocationManager.class);
        }

        String refusal() {
            if (keyguard == null || keyguard.isDeviceLocked() || keyguard.isKeyguardLocked()) return "locked";
            if (!HaleySensorRecord.live(context).contains(KEY)) return "disabled";
            if (context.checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) != PackageManager.PERMISSION_GRANTED) {
                return "denied";
            }
            try {
                return location != null && location.isProviderEnabled(LocationManager.GPS_PROVIDER) ? null : "off";
            } catch (RuntimeException unavailable) {
                return "off";
            }
        }

        void begin() {
            try {
                main.postDelayed(deadline, DEADLINE_MS);
                main.postDelayed(check, 250L);
                location.requestLocationUpdates(LocationManager.GPS_PROVIDER, 1000L, 0f, this, Looper.getMainLooper());
            } catch (SecurityException refused) {
                finish("denied", null);
            } catch (IllegalArgumentException unavailable) {
                finish("off", null);
            }
        }

        void checkAccess() {
            if (done) return;
            String refusal = refusal();
            if (refusal == null) main.postDelayed(check, 250L);
            else finish(refusal, null);
        }

        @Override public void onLocationChanged(Location sample) {
            if (done) return;
            String refusal = refusal();
            if (refusal != null) {
                finish(refusal, null);
                return;
            }
            if (!LocationManager.GPS_PROVIDER.equals(sample.getProvider()) || sample.isFromMockProvider()) return;
            long observed = sample.getElapsedRealtimeNanos();
            if (!HaleySensorLive.accepts(KEY, observed)) return;
            double accuracy = Build.VERSION.SDK_INT >= 26 && sample.hasSpeedAccuracy()
                    ? sample.getSpeedAccuracyMetersPerSecond() : -1d;
            Double measured = HaleySpeedSample.accept(raised, observed, SystemClock.elapsedRealtimeNanos(),
                    sample.hasSpeed(), sample.getSpeed(), accuracy);
            if (measured != null) {
                measuredAt = observed;
                finish("ok", measured);
            }
        }

        @Override public void onStatusChanged(String provider, int status, Bundle extras) { }
        @Override public void onProviderEnabled(String provider) { }
        @Override public void onProviderDisabled(String provider) { finish("off", null); }

        void finish(String status, Double speed) {
            if (done) return;
            done = true;
            if (running == this) running = null;
            main.removeCallbacks(deadline);
            main.removeCallbacks(check);
            if (location != null) {
                try { location.removeUpdates(this); } catch (RuntimeException ignored) { }
            }
            if (speed != null) {
                if (!HaleySensorLive.accepts(KEY, measuredAt)) {
                    result.success(Map.of("status", "stopped"));
                    return;
                }
                String refusal = refusal();
                if (refusal != null) {
                    result.success(Map.of("status", refusal));
                    return;
                }
            }
            result.success(speed == null ? Map.of("status", status) : Map.of("status", status, "mps", speed));
        }
    }
}
