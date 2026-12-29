package com.local.haley.agent;

import android.app.KeyguardManager;
import android.app.Service;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.content.pm.ServiceInfo;
import android.hardware.Sensor;
import android.hardware.SensorEvent;
import android.hardware.SensorEventListener;
import android.hardware.SensorManager;
import android.media.AudioManager;
import android.os.Build;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;
import android.os.SystemClock;
import android.view.KeyEvent;

import java.util.Map;

import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodChannel;

/**
 * Air gestures: a hand over the top of the phone skips, pauses or takes a screenshot, in any app and
 * with Haley's screen closed (owner, Dec 6: "all features are headless, including air gestures").
 *
 * <p>A foreground service under Haley's one notice, because Android gives no sensor to an app that is
 * not in front. The gestures are done here, so no engine is needed for a wave. Ignored while the
 * phone is locked: in a pocket it would skip tracks all day.
 */
public final class HaleyAirGestures extends Service {
    private static final Handler MAIN = new Handler(Looper.getMainLooper());
    private static volatile HaleyAirGestures current;
    private static MethodChannel.Result asked;
    /** Her screen's engine, which shows the last gesture. */
    private static MethodChannel screen;

    /** What the hand did. Pure, kept apart for the host check. */
    static final class Hand {
        static final long DOUBLE_MS = 650;
        private long near, wave;

        /** "palm_hover" or "double_wave" at once; "maybe_wave" when a second one may still follow; else null. */
        String feed(boolean isNear, long now) {
            if (isNear) { if (near == 0) near = now; return null; }
            if (near == 0) return null;
            long held = now - near;
            near = 0;
            if (held > 800 && held <= 3500) return "palm_hover";
            if (held < 25 || held > 800) return null;
            if (wave != 0 && now - wave < DOUBLE_MS) { wave = 0; return "double_wave"; }
            wave = now;
            return "maybe_wave";
        }
        /** The wave of [at] stayed alone. */
        boolean alone(long at) { if (wave != at) return false; wave = 0; return true; }
        void forget() { near = 0; wave = 0; }
    }

    // ------------------------------------------------------------- on and off

    private static SharedPreferences prefs(Context c) { return c.getSharedPreferences("haley_air_gestures", MODE_PRIVATE); }
    private static boolean wanted(Context c) { return prefs(c).getBoolean("on", false); }
    static boolean on() { return current != null; }
    static Service service() { return current; }

    private static void start(Context app, MethodChannel.Result then) {
        if (on()) { prefs(app).edit().putBoolean("on", true).apply(); if (then != null) then.success(true); return; }
        tell(false); // an earlier asking still waiting is answered, never left open
        asked = then;
        if (app.getSystemService(SensorManager.class).getDefaultSensor(Sensor.TYPE_PROXIMITY) == null) { tell(false); return; }
        try { app.startForegroundService(new Intent(app, HaleyAirGestures.class)); }
        catch (RuntimeException refused) { tell(false); }
    }

    private static void tell(boolean on) {
        MethodChannel.Result to = asked;
        asked = null;
        if (to != null) to.success(on);
    }

    /** Back on after a restart, an update, or her screen opening, when they were left on. */
    static void again(Context c) {
        Context app = c.getApplicationContext();
        if (!on() && wanted(app)) start(app, null);
    }

    public static void register(Context context, BinaryMessenger messenger, boolean isScreen) {
        Context app = context.getApplicationContext();
        MethodChannel channel = new MethodChannel(messenger, "haley/air_gestures");
        if (isScreen) { screen = channel; again(app); }
        channel.setMethodCallHandler((call, result) -> {
            switch (call.method) {
                case "isOn" -> result.success(on());
                case "start" -> start(app, result);
                case "stop" -> {
                    prefs(app).edit().putBoolean("on", false).apply();
                    HaleyAirGestures s = current;
                    if (s != null) s.end();
                    result.success(true);
                }
                case "try" -> result.success(act(app, String.valueOf(call.arguments)));
                default -> result.notImplemented();
            }
        });
    }

    // ------------------------------------------------------------- the service

    private final Hand hand = new Hand();
    private final SensorEventListener listener = new SensorEventListener() {
        @Override public void onSensorChanged(SensorEvent e) {
            if (locked()) { hand.forget(); return; }
            float far = e.sensor.getMaximumRange(), at = e.values[0];
            long now = SystemClock.elapsedRealtime();
            String did = hand.feed(at == 0f || at < far && at <= 4f, now);
            if ("maybe_wave".equals(did)) MAIN.postDelayed(() -> { if (hand.alone(now)) done("wave"); }, Hand.DOUBLE_MS);
            else if (did != null) done(did);
        }
        @Override public void onAccuracyChanged(Sensor s, int accuracy) { }
    };

    @Override public IBinder onBind(Intent i) { return null; }

    // Android may start this again by itself, with no intent at all.
    @Override public int onStartCommand(Intent intent, int flags, int id) {
        if (current != null) { tell(true); return START_STICKY; }
        try {
            current = this; // the shared notice says so from its first showing
            if (Build.VERSION.SDK_INT >= 34) startForeground(HaleyBackgroundWakeService.NOTICE, HaleySentry.notice(this), ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE);
            else startForeground(HaleyBackgroundWakeService.NOTICE, HaleySentry.notice(this));
            SensorManager sensors = getSystemService(SensorManager.class);
            if (!sensors.registerListener(listener, sensors.getDefaultSensor(Sensor.TYPE_PROXIMITY), SensorManager.SENSOR_DELAY_UI, MAIN))
                throw new IllegalStateException("No proximity sensor");
            prefs(this).edit().putBoolean("on", true).apply();
            tell(true);
            return START_STICKY;
        } catch (RuntimeException failure) {
            end();
            tell(false);
            return START_NOT_STICKY;
        }
    }

    private void end() {
        if (current != this) return;
        current = null;
        getSystemService(SensorManager.class).unregisterListener(listener);
        hand.forget();
        stopForeground(STOP_FOREGROUND_REMOVE);
        stopSelf();
        HaleySentry.keepNotice();
    }

    @Override public void onDestroy() { end(); super.onDestroy(); }

    private boolean locked() {
        KeyguardManager k = getSystemService(KeyguardManager.class);
        return k == null || k.isKeyguardLocked() || k.isDeviceLocked();
    }

    private void done(String gesture) {
        if (current != this || locked()) return;
        String did = act(this, gesture);
        if (screen != null) screen.invokeMethod("gesture", Map.of("gesture", gesture, "did", did));
    }

    /** Does what a gesture stands for, and says what was asked of the phone. */
    private static String act(Context c, String gesture) {
        switch (gesture) {
            case "wave": return key(c, KeyEvent.KEYCODE_MEDIA_NEXT, "Next track requested");
            case "palm_hover": return key(c, KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE, "Play or pause requested");
            case "double_wave":
                var control = com.privateagent.private_agent.AgentAccessibilityService.Companion.getInstance();
                return control != null && control.pressKey("screenshot") ? "Screenshot requested" : "Screenshot needs Screen Control";
            default: return "";
        }
    }

    private static String key(Context c, int key, String said) {
        AudioManager audio = c.getSystemService(AudioManager.class);
        audio.dispatchMediaKeyEvent(new KeyEvent(KeyEvent.ACTION_DOWN, key));
        audio.dispatchMediaKeyEvent(new KeyEvent(KeyEvent.ACTION_UP, key));
        return said;
    }
}
