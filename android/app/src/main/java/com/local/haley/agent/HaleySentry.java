package com.local.haley.agent;

import android.Manifest;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.content.pm.ServiceInfo;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.graphics.ImageFormat;
import android.graphics.Matrix;
import android.hardware.Sensor;
import android.hardware.SensorEvent;
import android.hardware.SensorEventListener;
import android.hardware.SensorManager;
import android.hardware.camera2.CameraCaptureSession;
import android.hardware.camera2.CameraCharacteristics;
import android.hardware.camera2.CameraDevice;
import android.hardware.camera2.CameraManager;
import android.hardware.camera2.CaptureRequest;
import android.media.AudioAttributes;
import android.media.Image;
import android.media.ImageReader;
import android.media.Ringtone;
import android.media.RingtoneManager;
import android.os.Build;
import android.os.Handler;
import android.os.HandlerThread;
import android.os.IBinder;
import android.os.Looper;
import android.os.PowerManager;
import android.os.SystemClock;
import android.util.Size;

import com.local.haley.agent.export.GeneratedImageCatalog;

import java.io.ByteArrayOutputStream;
import java.io.File;
import java.nio.ByteBuffer;
import java.text.SimpleDateFormat;
import java.util.Date;
import java.util.HashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.function.Consumer;

/**
 * Sentry: watches for the phone being moved, with the phone locked or Haley in the background, and
 * with no internet (owner, Dec 13). Each alarm takes a front camera photo and keeps it in Haley's
 * own pictures on this phone, before anything else is told.
 *
 * <p>A foreground service, because Android gives no motion and no camera to an app that is not in
 * front. It shows Haley's one notice, never a second one. The camera is open only for a photo.
 */
public final class HaleySentry extends Service {
    private static final Handler MAIN = new Handler(Looper.getMainLooper());
    private static volatile HaleySentry current;
    private static Consumer<Boolean> asked;
    /** Her screen's engine, for the spoken warning and Telegram; null while her screen is gone. */
    private static volatile Consumer<Map<String, Object>> screen;

    /** When movement is an alarm. Pure, kept apart for the host check. */
    static final class Motion {
        /** Time to put the phone down after arming. */
        static final long SETTLE_MS = 10_000;
        private static final float JOLT = 2.2f;
        private static final long GAP_MS = 6_000;
        private final long from;
        private float last = -1;
        private long alarmed = Long.MIN_VALUE / 2;

        Motion(long now) { from = now + SETTLE_MS; }

        boolean feed(float x, float y, float z, long now) {
            float size = (float) Math.sqrt(x * x + y * y + z * z);
            float change = last < 0 ? 0 : Math.abs(size - last);
            last = size;
            if (now < from || change <= JOLT || now - alarmed <= GAP_MS) return false;
            alarmed = now;
            return true;
        }
    }

    public static boolean armed() { return current != null; }

    private static volatile Context known;
    /** Armed by the owner and not disarmed by them: kept on disk, so a kill of Haley does not end it. */
    private static void wanted(Context c, boolean on) {
        if (c != null) known = c.getApplicationContext();
        Context app = known;
        if (app == null) return;
        try { app.getSharedPreferences("haley_sentry", Context.MODE_PRIVATE).edit().putBoolean("wanted", on).commit(); }
        catch (RuntimeException ignored) { }
    }

    /**
     * Haley came back after Android closed her (review of 0.1.1-dev, finding 11: Sentry lived only in
     * memory and stayed off with nobody told). Armed again; where Android refuses a camera or sensor
     * service from the background, a notice says Sentry is off and opens Haley to arm it.
     */
    public static void comeBack(Context c) {
        Context app = c.getApplicationContext();
        known = app;
        if (current != null) return;
        try { if (!app.getSharedPreferences("haley_sentry", Context.MODE_PRIVATE).getBoolean("wanted", false)) return; }
        catch (RuntimeException unreadable) { return; }
        try { app.startForegroundService(new Intent(app, HaleySentry.class)); HaleyDiagnostics.init(app); HaleyDiagnostics.line("sentry armed again after Haley was closed"); }
        catch (RuntimeException refused) {
            HaleyDiagnostics.init(app); HaleyDiagnostics.line("sentry not armed again: " + refused.getClass().getSimpleName());
            try {
                android.app.NotificationManager nm = app.getSystemService(android.app.NotificationManager.class);
                Intent haley = HaleyScreen.intent(app);
                if (nm == null) return;
                if (nm.getNotificationChannel(HaleyBackgroundWakeService.CHANNEL) == null)
                    nm.createNotificationChannel(new android.app.NotificationChannel(HaleyBackgroundWakeService.CHANNEL, "Haley wake", android.app.NotificationManager.IMPORTANCE_LOW));
                nm.notify(7413, new Notification.Builder(app, HaleyBackgroundWakeService.CHANNEL)
                        .setSmallIcon(com.privateagent.private_agent.R.drawable.ic_haley)
                        .setContentTitle("Sentry is off")
                        .setContentText("Android closed Haley and would not let Sentry start again by itself. Open Haley to arm it.")
                        .setContentIntent(haley == null ? null : android.app.PendingIntent.getActivity(app, 5, haley,
                                android.app.PendingIntent.FLAG_IMMUTABLE | android.app.PendingIntent.FLAG_UPDATE_CURRENT))
                        .setAutoCancel(true).build());
            } catch (RuntimeException ignored) { }
        }
    }
    public static void screen(Consumer<Map<String, Object>> to) { screen = to; }

    /** Asked for while her screen is in front. [then] hears whether it is really watching. */
    public static void arm(Context c, Consumer<Boolean> then) {
        if (current != null) { then.accept(true); return; }
        Context app = c.getApplicationContext();
        if (app.getSystemService(SensorManager.class).getDefaultSensor(Sensor.TYPE_ACCELEROMETER) == null) { then.accept(false); return; }
        tell(false); // an earlier asking still waiting is answered, never left open
        asked = then;
        try { app.startForegroundService(new Intent(app, HaleySentry.class)); }
        catch (RuntimeException refused) { tell(false); }
    }

    public static void disarm() {
        wanted(null, false);
        HaleySentry s = current;
        if (s != null) s.end();
    }

    private static void tell(boolean on) {
        Consumer<Boolean> to = asked;
        asked = null;
        if (to != null) to.accept(on);
    }

    private SensorManager sensors;
    private PowerManager.WakeLock awake;
    private Motion motion;
    private HandlerThread work;
    private Handler worker;
    private boolean taking;

    private final SensorEventListener listener = new SensorEventListener() {
        @Override public void onSensorChanged(SensorEvent e) {
            if (motion != null && motion.feed(e.values[0], e.values[1], e.values[2], SystemClock.elapsedRealtime())) moved();
        }
        @Override public void onAccuracyChanged(Sensor s, int accuracy) { }
    };

    @Override public int onStartCommand(Intent intent, int flags, int id) {
        if (current != null) { tell(true); return START_NOT_STICKY; }
        try {
            current = this; // the shared notice says so from its first showing
            Notification note = notice(this);
            boolean camera = camera();
            if (Build.VERSION.SDK_INT >= 34) startForeground(HaleyBackgroundWakeService.NOTICE, note,
                    camera ? ServiceInfo.FOREGROUND_SERVICE_TYPE_CAMERA : ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE);
            else if (Build.VERSION.SDK_INT >= 30 && camera) startForeground(HaleyBackgroundWakeService.NOTICE, note, ServiceInfo.FOREGROUND_SERVICE_TYPE_CAMERA);
            else startForeground(HaleyBackgroundWakeService.NOTICE, note);
            work = new HandlerThread("haley-sentry");
            work.start();
            worker = new Handler(work.getLooper());
            // The motion sensor stops when the processor sleeps, which is when Sentry is wanted.
            awake = getSystemService(PowerManager.class).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "haley:sentry");
            awake.acquire();
            motion = new Motion(SystemClock.elapsedRealtime());
            sensors = getSystemService(SensorManager.class);
            if (!sensors.registerListener(listener, sensors.getDefaultSensor(Sensor.TYPE_ACCELEROMETER), SensorManager.SENSOR_DELAY_NORMAL))
                throw new IllegalStateException("No motion sensor");
            log("armed, camera " + camera);
            wanted(this, true);
            HaleyBackgroundWakeService.refreshNotice();
            tell(true);
        } catch (RuntimeException failure) {
            log("could not arm: " + failure.getClass().getSimpleName() + " " + failure.getMessage());
            end();
            tell(false);
        }
        return START_NOT_STICKY;
    }

    private boolean camera() { return checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED; }

    private void end() {
        if (current != this) return;
        current = null;
        log("disarmed");
        motion = null;
        if (sensors != null) sensors.unregisterListener(listener);
        if (awake != null && awake.isHeld()) awake.release();
        if (work != null) work.quitSafely();
        stopForeground(STOP_FOREGROUND_REMOVE);
        stopSelf();
        keepNotice();
    }

    @Override public void onDestroy() { end(); super.onDestroy(); }
    @Override public IBinder onBind(Intent ignored) { return null; }

    // ------------------------------------------------------------- the one notice

    /** One of them stopped and took the shared notice with it, or changed what it says: whatever is
     * still on (Sentry, the bubble, air gestures) shows it again. */
    static void keepNotice() {
        HaleyBackgroundWakeService.refreshNotice();
        MAIN.post(() -> {
            Service s = current != null ? current : HaleyBubble.up() ? HaleyBubble.service()
                    : HaleyAirGestures.on() ? HaleyAirGestures.service() : HaleyAway.service();
            if (s != null) s.getSystemService(NotificationManager.class).notify(HaleyBackgroundWakeService.NOTICE, notice(s));
        });
    }

    static Notification notice(Context c) {
        Notification shared = HaleyBackgroundWakeService.sharedNotice();
        if (shared != null) return shared;
        c.getSystemService(NotificationManager.class).createNotificationChannel(new NotificationChannel(
                HaleyBackgroundWakeService.CHANNEL, "Haley background wake", NotificationManager.IMPORTANCE_LOW));
        Intent haley = HaleyScreen.intent(c);
        boolean sentry = armed(), bubble = HaleyBubble.up();
        Notification.Builder made = new Notification.Builder(c, HaleyBackgroundWakeService.CHANNEL)
                .setSmallIcon(com.privateagent.private_agent.R.drawable.ic_haley)
                .setContentTitle(sentry ? "Sentry armed" : bubble ? "The Haley bubble is on"
                        : HaleyAirGestures.on() ? "Air gestures are on"
                        : HaleyAway.receiving() != null ? HaleyAway.receiving() : "Taking requests from Telegram")
                .setContentText(sentry ? "Watching for movement. Tap here to open Haley."
                        : bubble ? "Tap it to talk. Hold it for more." : "Tap here to open Haley.")
                .setContentIntent(haley == null ? null : PendingIntent.getActivity(c, 4, haley,
                        PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT))
                .setVisibility(Notification.VISIBILITY_PUBLIC).setOngoing(true);
        if (bubble) made.addAction(new Notification.Action.Builder(null, "Hide the bubble", HaleyBubble.hideTap(c)).build());
        if (HaleyAway.receiving() != null) made.addAction(new Notification.Action.Builder(null, "Stop receiving", HaleyAway.stopReceiving(c)).build());
        return made.build();
    }

    // ------------------------------------------------------------- an alarm

    private void moved() {
        if (taking) return;
        taking = true;
        long at = System.currentTimeMillis();
        log("movement");
        if (screen == null) siren(); // nobody to speak the warning: her screen is gone
        if (!camera()) { finish(at, null); return; }
        new Shot(jpeg -> finish(at, jpeg)).take();
    }

    /** Keeps the photo, then tells her screen. */
    private void finish(long at, byte[] jpeg) {
        boolean kept = false;
        if (jpeg != null) {
            try {
                String when = new SimpleDateFormat("MMM d, h.mm.ss a", Locale.US).format(new Date(at));
                new GeneratedImageCatalog(new File(getNoBackupFilesDir(), "haley/generated"))
                        .register(HaleyGeneratedImages.libraryPng(jpeg, new int[2]), "Sentry photo " + when, at);
                kept = true;
            } catch (Exception failure) { log("photo not kept: " + failure.getMessage()); }
        }
        log("photo " + (jpeg == null ? "none" : "taken") + ", kept " + kept);
        Map<String, Object> told = new HashMap<>();
        told.put("at", at);
        told.put("jpeg", jpeg);
        told.put("kept", kept);
        MAIN.post(() -> {
            taking = false;
            Consumer<Map<String, Object>> to = screen;
            if (to != null) to.accept(told);
        });
    }

    private void siren() {
        try {
            Ringtone r = RingtoneManager.getRingtone(this, RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM));
            if (r == null) return;
            r.setAudioAttributes(new AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_ALARM).build());
            r.play();
            MAIN.postDelayed(r::stop, 5_000);
        } catch (RuntimeException noSound) { }
    }

    /** One photo from the front camera. Always answers, once: null when there is none. */
    private final class Shot {
        private final Consumer<byte[]> then;
        private CameraDevice camera;
        private ImageReader reader;
        private int turn;
        private long ready = Long.MAX_VALUE;
        private boolean done;

        Shot(Consumer<byte[]> then) { this.then = then; }

        void take() {
            worker.postDelayed(() -> answer(null), 8_000);
            worker.post(this::open);
        }

        private void open() {
            try {
                CameraManager cameras = getSystemService(CameraManager.class);
                String id = null;
                for (String one : cameras.getCameraIdList()) {
                    Integer faces = cameras.getCameraCharacteristics(one).get(CameraCharacteristics.LENS_FACING);
                    boolean front = faces != null && faces == CameraCharacteristics.LENS_FACING_FRONT;
                    if (id == null || front) id = one;
                    if (front) break;
                }
                if (id == null) { answer(null); return; }
                CameraCharacteristics what = cameras.getCameraCharacteristics(id);
                Integer stands = what.get(CameraCharacteristics.SENSOR_ORIENTATION);
                turn = stands == null ? 0 : stands;
                Size best = new Size(640, 480);
                for (Size s : what.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP).getOutputSizes(ImageFormat.JPEG))
                    if (s.getWidth() <= 1600 && s.getWidth() * s.getHeight() > best.getWidth() * best.getHeight()) best = s;
                reader = ImageReader.newInstance(best.getWidth(), best.getHeight(), ImageFormat.JPEG, 3);
                reader.setOnImageAvailableListener(this::picture, worker);
                cameras.openCamera(id, new CameraDevice.StateCallback() {
                    @Override public void onOpened(CameraDevice c) { camera = c; if (done) c.close(); else start(c); }
                    @Override public void onDisconnected(CameraDevice c) { camera = c; answer(null); c.close(); }
                    @Override public void onError(CameraDevice c, int error) { camera = c; log("camera error " + error); answer(null); c.close(); }
                }, worker);
            } catch (Exception refused) { log("camera: " + refused); answer(null); }
        }

        @SuppressWarnings("deprecation")
        private void start(CameraDevice c) {
            try {
                c.createCaptureSession(List.of(reader.getSurface()), new CameraCaptureSession.StateCallback() {
                    @Override public void onConfigured(CameraCaptureSession session) {
                        try {
                            CaptureRequest.Builder ask = c.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW);
                            ask.addTarget(reader.getSurface());
                            ready = SystemClock.elapsedRealtime() + 700; // the first frames are dark
                            session.setRepeatingRequest(ask.build(), null, worker);
                        } catch (Exception failed) { answer(null); }
                    }
                    @Override public void onConfigureFailed(CameraCaptureSession session) { answer(null); }
                }, worker);
            } catch (Exception failed) { answer(null); }
        }

        private void picture(ImageReader from) {
            byte[] jpeg;
            try (Image image = from.acquireLatestImage()) {
                if (image == null || done || SystemClock.elapsedRealtime() < ready) return;
                ByteBuffer data = image.getPlanes()[0].getBuffer();
                jpeg = new byte[data.remaining()];
                data.get(jpeg);
            } catch (RuntimeException failed) { answer(null); return; }
            answer(upright(jpeg));
        }

        private byte[] upright(byte[] jpeg) {
            if (turn == 0) return jpeg;
            Bitmap as = BitmapFactory.decodeByteArray(jpeg, 0, jpeg.length);
            if (as == null) return jpeg;
            Matrix m = new Matrix();
            m.postRotate(turn);
            ByteArrayOutputStream out = new ByteArrayOutputStream();
            Bitmap.createBitmap(as, 0, 0, as.getWidth(), as.getHeight(), m, true).compress(Bitmap.CompressFormat.JPEG, 90, out);
            return out.toByteArray();
        }

        private void answer(byte[] jpeg) {
            if (done) return;
            done = true;
            try { if (camera != null) camera.close(); } catch (RuntimeException gone) { }
            ImageReader r = reader;
            if (r != null) worker.postDelayed(r::close, 500);
            then.accept(jpeg);
        }
    }

    private void log(String line) {
        try { HaleyDiagnostics.init(this); HaleyDiagnostics.line("sentry " + line); } catch (RuntimeException ignored) { }
    }
}
