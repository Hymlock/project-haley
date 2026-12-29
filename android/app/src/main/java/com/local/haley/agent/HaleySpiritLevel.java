package com.local.haley.agent;

import android.content.Context;
import android.hardware.Sensor;
import android.hardware.SensorEvent;
import android.hardware.SensorEventListener;
import android.hardware.SensorManager;
import android.view.Surface;
import android.view.WindowManager;
import java.util.Arrays;
import java.util.List;
import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.EventChannel;

/** The visible level is a live local instrument, not a recorder. */
public final class HaleySpiritLevel implements EventChannel.StreamHandler, SensorEventListener {
    private final SensorManager manager;
    private final WindowManager window;
    private EventChannel.EventSink sink;
    private long lastSent;

    private HaleySpiritLevel(Context context) {
        manager = context.getApplicationContext().getSystemService(SensorManager.class);
        window = context.getApplicationContext().getSystemService(WindowManager.class);
    }

    public static void register(Context context, BinaryMessenger messenger) {
        new EventChannel(messenger, "haley/spirit_level")
                .setStreamHandler(new HaleySpiritLevel(context));
    }

    @Override public void onListen(Object ignored, EventChannel.EventSink target) {
        onCancel(null);
        sink = target;
        lastSent = 0;
        Sensor sensor = manager == null ? null : manager.getDefaultSensor(Sensor.TYPE_GRAVITY);
        if (sensor == null && manager != null) sensor = manager.getDefaultSensor(Sensor.TYPE_ACCELEROMETER);
        try {
            if (sensor != null && manager.registerListener(this, sensor, SensorManager.SENSOR_DELAY_UI)) return;
        } catch (RuntimeException ignoredRegistrationFailure) {
            // A device or sensor that won't register never produces a guessed level.
        }
        sink = null;
        target.error("UNAVAILABLE", "This phone could not start a motion sensor.", null);
        target.endOfStream();
    }

    @Override public void onCancel(Object ignored) {
        sink = null;
        if (manager != null) manager.unregisterListener(this);
    }

    static List<Object> frame(float x, float y, float z) {
        double g = Math.sqrt(x*x + y*y + z*z);
        // Freefall, fast bumps and invalid samples are not valid level readings.
        if (!Double.isFinite(g) || g < 6 || g > 14) return null;
        return Arrays.asList((double) x, (double) y, (double) z, HaleySensorFacts.levelWords(x, y, z));
    }

    /** Android sensor axes never rotate; display-relative directions must. */
    static List<Object> displayFrame(float x, float y, float z, int rotation) {
        switch (rotation) {
            case Surface.ROTATION_90: return frame(y, -x, z);
            case Surface.ROTATION_180: return frame(-x, -y, z);
            case Surface.ROTATION_270: return frame(-y, x, z);
            default: return frame(x, y, z);
        }
    }

    @Override public void onSensorChanged(SensorEvent event) {
        EventChannel.EventSink target = sink;
        if (target == null || (lastSent != 0 && event.timestamp - lastSent < 80_000_000L)) return;
        lastSent = event.timestamp;
        int rotation = window == null ? Surface.ROTATION_0 : window.getDefaultDisplay().getRotation();
        target.success(event.values.length < 3 ? null
                : displayFrame(event.values[0], event.values[1], event.values[2], rotation));
    }

    @Override public void onAccuracyChanged(Sensor sensor, int accuracy) { }
}
