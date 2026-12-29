package com.local.haley.agent;

import android.app.AlarmManager;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.pm.ServiceInfo;
import android.hardware.Sensor;
import android.hardware.SensorEvent;
import android.hardware.SensorEventListener;
import android.hardware.SensorManager;
import android.os.Build;
import android.os.Handler;
import android.os.HandlerThread;
import android.os.IBinder;
import android.os.Looper;
import android.os.SystemClock;
import android.os.VibrationEffect;
import android.os.Vibrator;

/**
 * Shake the phone or turn it face down to stop Haley's ringing timer (Stage 5 motion, owner's
 * plan: "flip face-down to silence, shake to stop an alarm"). Behind its own switch, off by
 * default. When a timer of Haley's ends, an exact alarm starts a short foreground service that
 * watches the accelerometer for at most two and a half minutes; a shake (three hard jolts within
 * a second and a half) or a turn face down (held for half a second, after being face up or on
 * edge) takes that timer's ring away. Nothing else listens, and nothing runs while no timer rings.
 */
public final class HaleyTimerGestures {
    private HaleyTimerGestures() {}

    static final String SWITCH = "flutter.haley_timer_gestures";
    static final String EXTRA_ID = "timer_id";

    static boolean on(Context c) {
        return c.getApplicationContext().getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE).getBoolean(SWITCH, false);
    }

    private static PendingIntent fire(Context c, int id) {
        Intent i = new Intent(c, Fire.class).setPackage(c.getPackageName()).putExtra(EXTRA_ID, id);
        return PendingIntent.getBroadcast(c, id, i, PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE);
    }

    /** When the timer [id] ends at [endsMs] (wall clock), listen for a shake or a flip. */
    static boolean schedule(Context context, int id, long endsMs) {
        Context c = context.getApplicationContext();
        if (!on(c)) return false;
        AlarmManager alarms = c.getSystemService(AlarmManager.class);
        if (alarms == null) return false;
        if (Build.VERSION.SDK_INT >= 31 && !alarms.canScheduleExactAlarms()) return false;
        alarms.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, endsMs, fire(c, id));
        return true;
    }

    /** Recheck the setting at the effect boundary: recognition is not permission. */
    static boolean silenceIfEnabled(java.util.function.BooleanSupplier enabled, Runnable silence) {
        if (!enabled.getAsBoolean()) return false;
        silence.run();
        return true;
    }

    static void cancel(Context context, int id) {
        Context c = context.getApplicationContext();
        AlarmManager alarms = c.getSystemService(AlarmManager.class);
        if (alarms != null) alarms.cancel(fire(c, id));
        Listen now = Listen.live;
        if (now != null) now.forget(id); // another timer may be ringing: it keeps its shake
    }

    public static void register(Context context, io.flutter.plugin.common.BinaryMessenger messenger) {
        final Context c = context.getApplicationContext();
        new io.flutter.plugin.common.MethodChannel(messenger, "haley/timer_gestures").setMethodCallHandler((call, result) -> {
            try {
                Number id = call.argument("id"), ends = call.argument("ends");
                switch (call.method) {
                    case "schedule":
                        result.success(id != null && ends != null && schedule(c, id.intValue(), ends.longValue()));
                        return;
                    case "cancel":
                        if (id != null) cancel(c, id.intValue());
                        result.success(true);
                        return;
                    default:
                        result.notImplemented();
                }
            } catch (RuntimeException e) {
                result.success(false);
            }
        });
    }

    /** The timer ended: start listening (an exact alarm may start a foreground service). */
    public static final class Fire extends BroadcastReceiver {
        @Override public void onReceive(Context context, Intent intent) {
            Context c = context.getApplicationContext();
            if (!on(c)) return;
            Intent s = new Intent(c, Listen.class).putExtra(EXTRA_ID, intent.getIntExtra(EXTRA_ID, -1));
            try {
                if (Build.VERSION.SDK_INT >= 26) c.startForegroundService(s); else c.startService(s);
            } catch (RuntimeException refused) {
                // Android refused a start from the background: the ring still works as before.
            }
        }
    }

    /** Pure motion test, kept apart for the host check. */
    static final class Detector {
        private final long[] jolts = new long[3];
        private int n = 0;
        private long downSince = -1;
        private boolean wasUp = false;

        /** One accelerometer sample (m/s², phone axes) at [ms]; true when it is a shake or a flip. */
        boolean feed(float x, float y, float z, long ms) {
            double g = Math.sqrt(x * x + y * y + z * z);
            if (g > 24) {
                if (n == 0 || ms - jolts[(n - 1) % 3] > 120) {
                    jolts[n % 3] = ms;
                    n++;
                    if (n >= 3 && ms - jolts[(n - 3) % 3] <= 1500) return true;
                }
            }
            if (z > -3) wasUp = true;
            if (z < -8.5 && Math.abs(x) < 3 && Math.abs(y) < 3 && wasUp) {
                if (downSince < 0) downSince = ms;
                return ms - downSince >= 500;
            }
            downSince = -1;
            return false;
        }
    }

    /** The timers ringing now. Pure, kept apart for the host check. */
    static final class Ringing {
        private final java.util.TreeSet<Integer> ids = new java.util.TreeSet<>();
        synchronized void add(int id) { if (id >= 0) ids.add(id); }
        /** True when [id] was the last one ringing. */
        synchronized boolean forget(int id) { return ids.remove(id) && ids.isEmpty(); }
        synchronized int[] all() {
            int[] out = new int[ids.size()];
            int n = 0;
            for (int id : ids) out[n++] = id;
            return out;
        }
    }

    public static final class Listen extends Service implements SensorEventListener {
        private static final long LONGEST_MS = 150_000;
        private final Detector detector = new Detector();
        private HandlerThread thread;
        private final Ringing ringing = new Ringing();
        private final Handler main = new Handler(Looper.getMainLooper());
        private final Runnable over = this::stopSelf;
        static volatile Listen live;

        /** That timer was stopped another way. The last one gone ends the listening. */
        void forget(int id) {
            if (ringing.forget(id)) main.post(this::stopSelf);
        }

        @Override public IBinder onBind(Intent intent) { return null; }

        @Override public int onStartCommand(Intent intent, int flags, int startId) {
            ringing.add(intent == null ? -1 : intent.getIntExtra(EXTRA_ID, -1));
            live = this;
            NotificationManager nm = getSystemService(NotificationManager.class);
            if (nm != null && Build.VERSION.SDK_INT >= 26) {
                nm.createNotificationChannel(new NotificationChannel("haley_timer_gesture", "Timer gestures", NotificationManager.IMPORTANCE_MIN));
            }
            Notification note = (Build.VERSION.SDK_INT >= 26 ? new Notification.Builder(this, "haley_timer_gesture") : new Notification.Builder(this))
                    .setSmallIcon(com.privateagent.private_agent.R.drawable.ic_haley)
                    .setContentTitle("Shake or turn the phone face down to stop the timer")
                    .setOngoing(true)
                    .build();
            try {
                if (Build.VERSION.SDK_INT >= 34) startForeground(7299, note, ServiceInfo.FOREGROUND_SERVICE_TYPE_SHORT_SERVICE);
                else startForeground(7299, note);
            } catch (RuntimeException refused) {
                stopSelf();
                return START_NOT_STICKY;
            }
            SensorManager sm = getSystemService(SensorManager.class);
            Sensor accel = sm == null ? null : sm.getDefaultSensor(Sensor.TYPE_ACCELEROMETER);
            if (accel == null) {
                stopSelf();
                return START_NOT_STICKY;
            }
            if (thread == null) {
                thread = new HandlerThread("haley-timer-gesture");
                thread.start();
                sm.registerListener(this, accel, SensorManager.SENSOR_DELAY_GAME, new Handler(thread.getLooper()));
            }
            main.removeCallbacks(over);
            main.postDelayed(over, LONGEST_MS);
            return START_NOT_STICKY;
        }

        @Override public void onSensorChanged(SensorEvent e) {
            if (!on(this)) {
                main.post(this::stopSelf);
                return;
            }
            if (!detector.feed(e.values[0], e.values[1], e.values[2], SystemClock.elapsedRealtime())) return;
            silenceIfEnabled(() -> on(this), () -> {
                NotificationManager nm = getSystemService(NotificationManager.class);
                if (nm != null) for (int id : ringing.all()) nm.cancel(id);
                Vibrator v = getSystemService(Vibrator.class);
                if (v != null && Build.VERSION.SDK_INT >= 26) v.vibrate(VibrationEffect.createOneShot(60, VibrationEffect.DEFAULT_AMPLITUDE));
            });
            main.post(this::stopSelf);
        }

        @Override public void onAccuracyChanged(Sensor s, int a) { }

        /** Android 15 ends a short service after three minutes; stop first. */
        @Override public void onTimeout(int startId, int fgsType) { stopSelf(); }

        @Override public void onDestroy() {
            if (live == this) live = null;
            SensorManager sm = getSystemService(SensorManager.class);
            if (sm != null) sm.unregisterListener(this);
            if (thread != null) thread.quitSafely();
            main.removeCallbacksAndMessages(null);
            super.onDestroy();
        }
    }
}
