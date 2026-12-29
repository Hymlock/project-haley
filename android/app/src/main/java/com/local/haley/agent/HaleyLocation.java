package com.local.haley.agent;

import android.Manifest;
import android.content.Context;
import android.content.pm.PackageManager;
import android.location.Location;
import android.location.LocationManager;
import android.os.Build;
import android.os.CancellationSignal;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;

import java.util.HashMap;
import java.util.Map;
import java.util.concurrent.atomic.AtomicBoolean;

import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodChannel;

/**
 * Where the phone is, for "nearest" answers (owner approved precise location Dec 6 2026).
 *
 * One fresh fix when asked, never in the background and never stored. Without the owner's
 * permission it answers "denied" and the caller says so; it does not fall back silently.
 */
public final class HaleyLocation {
    private static final String CHANNEL = "com.local.haley/location";
    private static final long WAIT_MS = 9000;
    private static final long FRESH_MS = 2 * 60 * 1000;

    private HaleyLocation() {}

    public static void register(Context context, BinaryMessenger messenger) {
        Context app = context.getApplicationContext();
        new MethodChannel(messenger, CHANNEL).setMethodCallHandler((call, result) -> {
            if ("fix".equals(call.method)) fix(app, result);
            else if ("speed".equals(call.method)) HaleyPhoneSpeed.read(app, result);
            else result.notImplemented();
        });
    }

    private static Map<String, Object> status(String status) {
        Map<String, Object> out = new HashMap<>();
        out.put("status", status);
        return out;
    }

    private static Map<String, Object> found(Location at, boolean precise) {
        Map<String, Object> out = status("ok");
        out.put("lat", at.getLatitude());
        out.put("lon", at.getLongitude());
        out.put("accuracy", at.hasAccuracy() ? (double) at.getAccuracy() : -1d);
        out.put("precise", precise);
        return out;
    }

    private static void fix(Context context, MethodChannel.Result result) {
        boolean fine = context.checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED;
        boolean coarse = context.checkSelfPermission(Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED;
        if (!fine && !coarse) { result.success(status("denied")); return; }
        LocationManager manager = context.getSystemService(LocationManager.class);
        if (manager == null || !manager.isLocationEnabled()) { result.success(status("off")); return; }
        String provider = null;
        if (Build.VERSION.SDK_INT >= 31 && manager.isProviderEnabled(LocationManager.FUSED_PROVIDER)) provider = LocationManager.FUSED_PROVIDER;
        else if (fine && manager.isProviderEnabled(LocationManager.GPS_PROVIDER)) provider = LocationManager.GPS_PROVIDER;
        else if (manager.isProviderEnabled(LocationManager.NETWORK_PROVIDER)) provider = LocationManager.NETWORK_PROVIDER;
        if (provider == null) { result.success(status("off")); return; }

        AtomicBoolean done = new AtomicBoolean();
        Handler main = new Handler(Looper.getMainLooper());
        CancellationSignal cancel = new CancellationSignal();
        final String used = provider;
        Runnable giveUp = () -> {
            if (!done.compareAndSet(false, true)) return;
            cancel.cancel();
            // A recent fix is still honest; an old one is not offered as where the owner is.
            Location last = null;
            try { last = manager.getLastKnownLocation(used); } catch (SecurityException | IllegalArgumentException ignored) { }
            if (last != null && SystemClock.elapsedRealtimeNanos() - last.getElapsedRealtimeNanos() < FRESH_MS * 1_000_000L)
                result.success(found(last, fine));
            else result.success(status("timeout"));
        };
        main.postDelayed(giveUp, WAIT_MS);
        try {
            if (Build.VERSION.SDK_INT >= 30) {
                manager.getCurrentLocation(provider, cancel, context.getMainExecutor(), at -> {
                    if (at == null) { main.removeCallbacks(giveUp); giveUp.run(); return; }
                    if (!done.compareAndSet(false, true)) return;
                    main.removeCallbacks(giveUp);
                    result.success(found(at, fine));
                });
            } else {
                manager.requestSingleUpdate(provider, at -> {
                    if (!done.compareAndSet(false, true)) return;
                    main.removeCallbacks(giveUp);
                    result.success(found(at, fine));
                }, Looper.getMainLooper());
            }
        } catch (SecurityException | IllegalArgumentException refused) {
            if (done.compareAndSet(false, true)) {
                main.removeCallbacks(giveUp);
                result.success(status("denied"));
            }
        }
    }
}
