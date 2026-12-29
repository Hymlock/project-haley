package com.local.haley.agent;

import android.content.Context;
import android.hardware.Sensor;
import android.hardware.SensorEvent;
import android.hardware.SensorEventListener;
import android.hardware.SensorManager;
import android.os.Handler;
import android.os.HandlerThread;
import java.util.Locale;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.regex.Pattern;

/**
 * The phone's own sensors, read once when asked (master list: phone sensor suite): which way
 * the phone faces, how bright it is, air pressure and the altitude it gives, room temperature.
 * No permission is needed for any of them. A phone without the sensor says so; nothing is
 * guessed (honesty rule). One reading waits at most {@link #WAIT_MS} on its own thread, so
 * the caller's thread never receives sensor callbacks it is blocking.
 */
final class HaleySensorFacts {
    private HaleySensorFacts() {}

    static final long WAIT_MS = 700;

    static final Pattern COMPASS = Pattern.compile(
            "^(?:(?:please |tell me |hey haley |haley )*)(?:which way is north|where is north|which (?:way|direction) am i (?:facing|pointing|headed|heading)"
            + "|what (?:way|direction) am i (?:facing|pointing|headed|heading)|what(?:'s|s| is) my (?:heading|direction|bearing)"
            + "|(?:use |check )?(?:the )?compass(?: heading| reading)?|what does the compass say|which way is (?:south|east|west))[?.! ]*$",
            Pattern.CASE_INSENSITIVE);
    private static final Pattern CARDINAL = Pattern.compile(
            "\\b(?:which way is|where is) (north|east|south|west)[?.! ]*$", Pattern.CASE_INSENSITIVE);
    static final Pattern LIGHT = Pattern.compile(
            "^(?:(?:please |tell me )*)(?:how (?:bright|dark) is it(?: in here| here| right now)?|what(?:'s|s| is) the light level(?: in here| here)?"
            + "|(?:measure|check|read) the light(?: level)?|how much light is (?:there|in here))[?.! ]*$", Pattern.CASE_INSENSITIVE);
    static final Pattern PRESSURE = Pattern.compile(
            "^(?:(?:please |tell me )*)(?:what(?:'s|s| is) the (?:air |barometric |atmospheric )?pressure(?: here| right now)?"
            + "|(?:read|check) the barometer|what does the barometer say)[?.! ]*$", Pattern.CASE_INSENSITIVE);
    static final Pattern ALTITUDE = Pattern.compile(
            "^(?:(?:please |tell me )*)(?:what(?:'s|s| is) (?:my|the|our) (?:altitude|elevation)(?: here| right now)?|how high (?:up )?am i"
            + "|how high (?:up )?are we|how far above sea level (?:am i|are we))[?.! ]*$", Pattern.CASE_INSENSITIVE);
    static final Pattern ROOM = Pattern.compile(
            "^(?:(?:please |tell me )*)(?:what(?:'s|s| is) the (?:room |air )?temperature (?:in here|here|in this room)"
            + "|how (?:hot|cold|warm) is it in here|what(?:'s|s| is) the room temperature)[?.! ]*$", Pattern.CASE_INSENSITIVE);

    static final Pattern LEVEL = Pattern.compile(
            "^(?:(?:please |tell me |hey haley |haley )*)(?:is (?:this|it|that|the phone)(?: sitting| lying)? (?:straight|level|flat|even|crooked|tilted)"
            + "|(?:use |be |act as )?(?:a |the |my )?(?:spirit |bubble )?level|check (?:if )?(?:this |it )?(?:is )?(?:straight|level)"
            + "|how (?:tilted|crooked|level|straight) is (?:this|it|that|the phone)|which way (?:is (?:this|it) )?(?:tilting|leaning|tilted))[?.! ]*$",
            Pattern.CASE_INSENSITIVE);

    static final Pattern SOUND = Pattern.compile(
            "^(?:(?:please |tell me |hey haley |haley )*)(?:how (?:loud|noisy|quiet) is it(?: in here| here| right now)?"
            + "|what(?:'s|s| is) the (?:noise|sound|decibel) level(?: in here| here| right now)?|(?:measure|check|read) the (?:noise|sound)(?: level)?"
            + "|(?:open |use )?(?:a |the )?(?:sound|noise|decibel) meter|how many decibels(?: is it)?(?: in here)?)[?.! ]*$",
            Pattern.CASE_INSENSITIVE);

    /** The reply, or null when the words are not about these sensors. */
    static String answer(Context context, String said) {
        String t = said.trim();
        if (COMPASS.matcher(t).matches()) return compass(context, t);
        if (LIGHT.matcher(t).matches()) return light(context);
        if (ALTITUDE.matcher(t).matches()) return altitude(context);
        if (PRESSURE.matcher(t).matches()) return pressure(context);
        if (ROOM.matcher(t).matches()) return room(context);
        if (LEVEL.matcher(t).matches()) return level(context);
        if (SOUND.matcher(t).matches()) return sound(context);
        if (HaleySonar.ASK.matcher(t).matches()) return HaleySonar.answer(context);
        return null;
    }

    private static String compass(Context context, String asked) {
        float[] v = read(context, Sensor.TYPE_ROTATION_VECTOR, "heading_deg", true);
        if (v == null) v = read(context, Sensor.TYPE_GEOMAGNETIC_ROTATION_VECTOR, "heading_deg", true);
        double[] heading = HaleySensorLive.heading(v);
        if (heading == null) return "I couldn't get a reliable magnetic compass reading. Hold it flat and move away from metal, then ask again.";
        int degrees = HaleyCompassProof.roundedDegrees(heading[0]);
        var request = CARDINAL.matcher(asked);
        if (request.find()) {
            String direction = request.group(1).toLowerCase(Locale.US);
            int target = switch (direction) {
                case "east" -> 90;
                case "south" -> 180;
                case "west" -> 270;
                default -> 0;
            };
            int turn = HaleyCompassProof.turnTo(degrees, target);
            String name = direction.equals("north") ? "Magnetic north" :
                    direction.substring(0, 1).toUpperCase(Locale.US) + direction.substring(1) + " on the magnetic compass";
            return name + (Math.abs(turn) < 3 ? " is straight ahead of the top of the phone."
                    : turn == -180 ? " is directly behind the top of the phone."
                    : " is about " + Math.abs(turn) + " degrees to the " + (turn < 0 ? "left." : "right."));
        }
        return "The top of the phone points " + direction(degrees) + ", about " + degrees
                + " degrees from magnetic north. Hold it flat and away from metal for the best reading.";
    }

    private static String level(Context context) {
        float[] g = read(context, Sensor.TYPE_GRAVITY);
        if (g == null) g = read(context, Sensor.TYPE_ACCELEROMETER);
        if (g == null) return missing(context, Sensor.TYPE_ACCELEROMETER, "motion sensor", "whether it is level");
        return levelWords(g[0], g[1], g[2]);
    }

    /**
     * A spirit level from gravity on the phone's axes (x right, y up the screen, z out of it):
     * lying flat, how far it tips each way; on its long or short edge, how far that edge is off.
     */
    static String levelWords(float x, float y, float z) {
        double ax = Math.abs(x), ay = Math.abs(y), az = Math.abs(z);
        if (ax + ay + az < 3) return "I couldn't get a steady reading; hold the phone still and ask again.";
        String verdict;
        if (az >= ax && az >= ay) {
            double side = Math.toDegrees(Math.atan2(x, az)), front = Math.toDegrees(Math.atan2(y, az));
            double worst = Math.max(Math.abs(side), Math.abs(front));
            if (worst < 0.5) return "Lying flat, it is level.";
            StringBuilder b = new StringBuilder("Lying flat, it tips ");
            if (Math.abs(side) >= 0.5) b.append(String.format(Locale.US, "%.1f degrees %s", Math.abs(side), side > 0 ? "down to the left" : "down to the right"));
            if (Math.abs(side) >= 0.5 && Math.abs(front) >= 0.5) b.append(" and ");
            if (Math.abs(front) >= 0.5) b.append(String.format(Locale.US, "%.1f degrees %s", Math.abs(front), front > 0 ? "down toward the bottom edge" : "down toward the top edge"));
            verdict = worst < 2 ? ". Nearly level." : ".";
            return b + verdict;
        }
        // On an edge: the edge resting on the surface is level when gravity has no sideways part.
        boolean upright = ay >= ax;
        double off = upright ? Math.toDegrees(Math.atan2(x, ay)) : Math.toDegrees(Math.atan2(y, ax));
        String edge = upright ? "Standing on its short edge" : "On its long edge";
        if (Math.abs(off) < 0.5) return edge + ", it is level.";
        String low = upright ? (off * (y > 0 ? 1 : -1) > 0 ? "left" : "right") : (off * (x > 0 ? 1 : -1) > 0 ? "bottom" : "top");
        return String.format(Locale.US, "%s, it is %.1f degrees off, low %s%s", edge, Math.abs(off),
                upright ? "on the " + low + " side" : "at the " + low + " end of the screen", Math.abs(off) < 2 ? ". Nearly level." : ".");
    }

    /**
     * Sound level: 1.5 seconds of the microphone's loudness, nothing recorded or kept. Phone
     * microphones are not calibrated, so the number is rough (offset from full scale).
     */
    private static String sound(Context context) {
        if (context.checkSelfPermission(android.Manifest.permission.RECORD_AUDIO) != android.content.pm.PackageManager.PERMISSION_GRANTED) {
            return "I need microphone access to measure the sound level. Turn it on for Haley in Permissions.";
        }
        int rate = 16000;
        int min = android.media.AudioRecord.getMinBufferSize(rate, android.media.AudioFormat.CHANNEL_IN_MONO, android.media.AudioFormat.ENCODING_PCM_16BIT);
        if (min <= 0) return "I couldn't open the microphone to measure the sound level.";
        android.media.AudioRecord rec = null;
        try {
            int src = android.os.Build.VERSION.SDK_INT >= 24 ? android.media.MediaRecorder.AudioSource.UNPROCESSED : android.media.MediaRecorder.AudioSource.MIC;
            rec = new android.media.AudioRecord(src, rate, android.media.AudioFormat.CHANNEL_IN_MONO, android.media.AudioFormat.ENCODING_PCM_16BIT, Math.max(min, rate));
            if (rec.getState() != android.media.AudioRecord.STATE_INITIALIZED) {
                rec.release();
                rec = new android.media.AudioRecord(android.media.MediaRecorder.AudioSource.MIC, rate, android.media.AudioFormat.CHANNEL_IN_MONO,
                        android.media.AudioFormat.ENCODING_PCM_16BIT, Math.max(min, rate));
            }
            if (rec.getState() != android.media.AudioRecord.STATE_INITIALIZED) return "I couldn't open the microphone to measure the sound level.";
            short[] buf = new short[rate / 10];
            rec.startRecording();
            double peak = -200, sum = 0;
            int blocks = 0, total = 0;
            long silent = 0;
            for (int i = 0; i < 15; i++) {
                int n = rec.read(buf, 0, buf.length);
                if (n <= 0) continue;
                double e = 0;
                for (int k = 0; k < n; k++) { e += (double) buf[k] * buf[k]; if (buf[k] == 0) silent++; }
                total += n;
                if (i < 3) continue; // the first 0.3 s settles
                double db = dbfs(Math.sqrt(e / n));
                sum += db;
                blocks++;
                peak = Math.max(peak, db);
            }
            if (blocks == 0 || silent > total * 0.95) {
                return "The microphone gave me only silence, so another app may be using it. Try again in a moment.";
            }
            return soundWords(sum / blocks, peak);
        } catch (RuntimeException e) {
            return "I couldn't open the microphone to measure the sound level.";
        } finally {
            if (rec != null) {
                try { rec.stop(); } catch (RuntimeException ignored) { }
                rec.release();
            }
        }
    }

    static double dbfs(double rms) {
        return rms <= 0 ? -120 : 20 * Math.log10(rms / 32768.0);
    }

    /** Average and loudest level, full-scale dB, said as a rough sound pressure level. */
    static String soundWords(double meanDbfs, double peakDbfs) {
        long mean = Math.round(meanDbfs + 90), peak = Math.round(peakDbfs + 90);
        String feel = mean < 35 ? "very quiet" : mean < 50 ? "quiet, like a calm room" : mean < 65 ? "about normal talking"
                : mean < 85 ? "loud, like a busy street" : "very loud, enough to harm hearing over hours (the microphone may top out here)";
        return String.format(Locale.US, "Roughly %d decibels, %s%s. Phone microphones are not calibrated, so take it as a guide.",
                mean, feel, peak - mean >= 10 ? String.format(Locale.US, ", with peaks near %d", peak) : "");
    }

    static String direction(int degrees) {
        String[] names = {"north", "northeast", "east", "southeast", "south", "southwest", "west", "northwest"};
        return names[Math.round(((degrees % 360) + 360) % 360 / 45f) % 8];
    }

    private static String light(Context context) {
        float[] v = readScalar(context, Sensor.TYPE_LIGHT, "light_lux");
        if (v == null) return missing(context, Sensor.TYPE_LIGHT, "light sensor", "the light level");
        float lux = v[0];
        String feel = lux < 10 ? "dark" : lux < 100 ? "dim" : lux < 1000 ? "normal indoor light" : lux < 10000 ? "very bright" : "daylight bright";
        return String.format(Locale.US, "The light sensor reads about %d lux, which is %s.", Math.round(lux), feel);
    }

    private static String pressure(Context context) {
        float[] v = readScalar(context, Sensor.TYPE_PRESSURE, "pressure_hpa");
        if (v == null) return missing(context, Sensor.TYPE_PRESSURE, "barometer", "the air pressure");
        return String.format(Locale.US, "The air pressure here is %.0f hectopascals.", v[0]);
    }

    private static String altitude(Context context) {
        float[] v = readScalar(context, Sensor.TYPE_PRESSURE, "pressure_hpa");
        if (v == null) return missing(context, Sensor.TYPE_PRESSURE, "barometer", "the altitude");
        float metres = SensorManager.getAltitude(SensorManager.PRESSURE_STANDARD_ATMOSPHERE, v[0]);
        return String.format(Locale.US, "About %d metres above sea level, worked out from air pressure, so the weather "
                + "can move it by tens of metres.", Math.round(metres));
    }

    private static String room(Context context) {
        float[] v = readScalar(context, Sensor.TYPE_AMBIENT_TEMPERATURE, "room_c");
        if (v == null) return missing(context, Sensor.TYPE_AMBIENT_TEMPERATURE,
                "room temperature sensor", "the room temperature");
        return String.format(Locale.US, "The room temperature sensor reads %.1f degrees Celsius.", v[0]);
    }

    private static String missing(Context context, int type, String name, String what) {
        SensorManager sensors = context.getSystemService(SensorManager.class);
        boolean has = sensors != null && sensors.getDefaultSensor(type) != null;
        return has ? "I couldn't get a reading from the " + name + " just now."
                : "This phone has no " + name + ", so I can't read " + what + ".";
    }

    /** One reading of the sensor, or null when there is none or it does not answer in time. */
    static float[] read(Context context, int type) { return read(context, type, null); }

    /** Wait for an observation the recording session will still accept. */
    static float[] read(Context context, int type, String stream) {
        return read(context, type, stream, false);
    }

    private static float[] readScalar(Context context, int type, String stream) {
        return read(context, type, stream, false, true);
    }

    private static float[] read(Context context, int type, String stream, boolean compass) {
        return read(context, type, stream, compass, false);
    }

    record Observed(long at, float[] values) {}

    private static float[] read(Context context, int type, String stream, boolean compass, boolean scalar) {
        Observed result = observe(context, type, stream, compass, scalar);
        return result == null ? null : result.values();
    }

    static Observed observe(Context context, int type, String stream) {
        return observe(context, type, stream, false, false);
    }

    private static Observed observe(Context context, int type, String stream, boolean compass, boolean scalar) {
        SensorManager sensors = context.getSystemService(SensorManager.class);
        if (sensors == null) return null;
        Sensor sensor = sensors.getDefaultSensor(type);
        if (sensor == null) return null;
        final Observed[] got = new Observed[1];
        final CountDownLatch done = new CountDownLatch(1);
        HandlerThread thread = new HandlerThread("haley-sensor");
        thread.start();
        final long requested = HaleySensorLive.observationTime();
        SensorEventListener listener = new SensorEventListener() {
            @Override public void onSensorChanged(SensorEvent event) {
                if (compass && (event.accuracy < SensorManager.SENSOR_STATUS_ACCURACY_MEDIUM
                        || !HaleyCompassProof.fresh(event.timestamp, requested, HaleySensorLive.observationTime())
                        || HaleySensorLive.heading(event.values) == null)) return;
                if (scalar && !HaleySensorFactProof.scalar(stream, event.values)) return;
                if (got[0] == null && (stream == null || HaleySensorLive.accepts(stream, event.timestamp))) {
                    got[0] = new Observed(event.timestamp, event.values.clone());
                    done.countDown();
                }
            }
            @Override public void onAccuracyChanged(Sensor s, int accuracy) { }
        };
        try {
            if (!sensors.registerListener(listener, sensor, SensorManager.SENSOR_DELAY_UI, new Handler(thread.getLooper()))) return null;
            if (!done.await(WAIT_MS, TimeUnit.MILLISECONDS)) return null;
            Observed sample = got[0];
            // The reset may have happened after the sensor callback accepted this event.
            return sample != null && (stream == null || HaleySensorLive.accepts(stream, sample.at()))
                    ? sample : null;
        } catch (SecurityException refused) {
            return null;
        } catch (InterruptedException stop) {
            Thread.currentThread().interrupt();
            return null;
        } finally {
            sensors.unregisterListener(listener);
            thread.quitSafely();
        }
    }
}
