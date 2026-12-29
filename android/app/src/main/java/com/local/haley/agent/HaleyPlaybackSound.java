package com.local.haley.agent;

import android.Manifest;
import android.app.*;
import android.content.*;
import android.content.pm.PackageManager;
import android.content.pm.ServiceInfo;
import android.media.*;
import android.media.projection.*;
import android.os.*;
import java.util.List;

/**
 * The owner's "Remove what the phone is playing" switch (owner, Dec 11): other apps' sound is
 * captured with Android's own playback capture and used only as the echo canceller's reference,
 * so music and videos coming out of the phone's speaker, a Bluetooth speaker or a car radio are
 * taken out of the microphone. The sound stays in a few seconds of memory: never saved, never
 * recognised, never sent.
 *
 * <p>While a capture session is open Android shows its screen casting icon, and an app cannot
 * hide it. So this is off until the owner turns it on (Dec 12): while she listens other apps are
 * asked to wait instead (HaleyListenFocus), which shows nothing. Turned on, the session is open
 * only while media plays and her microphone hears it (owner, Dec 12), where Android lets one yes be used again (up to
 * 13). From Android 14 each session needs a new yes, so there it stays open once given.
 *
 * <p>The owner starts a capture session explicitly; opening Haley never opens the dialog.
 * With no picture captured an approved session can hold
 * while the phone is locked. Apps that refuse capture (some music services) come as silence, and
 * then the microphone is left as it is. It captures only while Haley is listening.
 */
public final class HaleyPlaybackSound extends Service {
    private static final String PREFS = "haley_wake", KEY = "capture_playback_shown";

    static final HaleyEchoReference reference = new HaleyEchoReference();
    private static volatile HaleyPlaybackSound current;
    private static volatile boolean running, asking, reminded;
    /** When Android's question was last put up: a question left open (the screen went away under it) blocks Resume for a minute at most. */
    private static volatile long askedAt;
    private static volatile long wantedUntil, alwaysUntil;
    /** The delay last measured for each output, so the next conversation starts with it. */
    private static final java.util.Map<String, Integer> delays = new java.util.concurrent.ConcurrentHashMap<>();

    static boolean on(Context c) {
        return c.getApplicationContext().getSharedPreferences(PREFS, Context.MODE_PRIVATE).getBoolean(KEY, false);
    }

    static void setOn(Context activity, boolean on) {
        activity.getApplicationContext().getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putBoolean(KEY, on).apply();
        if (on) { ask(activity); return; }
        // Off also takes back the button in her notice; a question still open is refused when answered.
        reminded = false;
        stop();
        HaleyBackgroundWakeService.refreshNotice();
    }

    /** Android's permission is held right now. */
    static boolean held() { HaleyPlaybackSound s = current; return s != null && (s.projection != null || s.grant != null); }
    /** The reference is being filled. */
    static boolean running() { return running; }
    /** What is playing really reaches the canceller; an app that refuses capture comes as silence. */
    static boolean hears() { return running && reference.audible(1000); }

    /** Media on the phone this loud in her microphone is worth taking out: well over a quiet room, so not headphones. */
    private static final double HEARD = 100;

    /**
     * Haley is listening and read [n] samples: [always] during a conversation, otherwise only while
     * something plays. Where a session can be opened on demand, it also takes the microphone
     * hearing something; once open it stays until the media stops.
     */
    static void want(boolean always, short[] pcm, int n) {
        HaleyPlaybackSound here = current;
        if (here != null && here.grant != null && !running) {
            double sum = 0;
            for (int i = 0; i < n; i++) sum += (double) pcm[i] * pcm[i];
            if (n == 0 || Math.sqrt(sum / n) < HEARD) return;
        }
        want(always);
    }

    private static void want(boolean always) {
        long now = SystemClock.elapsedRealtime();
        wantedUntil = now + 3000;
        if (always) alwaysUntil = now + 3000;
        HaleyPlaybackSound s = current;
        if (s != null && !running) synchronized (s.gate) { s.gate.notifyAll(); }
    }

    /** How loud her microphone has been over the last few seconds, and whether media could be heard in it at the last wake. */
    private static volatile double level;
    private static volatile boolean mediaAtWake;

    /** What the wake microphone read, before anything is taken out of it. */
    static void level(short[] pcm, int n) {
        double sum = 0;
        for (int i = 0; i < n; i++) sum += (double) pcm[i] * pcm[i];
        if (n > 0) level += 0.005 * (Math.sqrt(sum / n) - level);
    }

    static void woke(Context c) {
        AudioManager audio = c.getSystemService(AudioManager.class);
        mediaAtWake = !on(c) && level > HEARD && audio != null && HaleyMediaPlaying.now(c);
    }

    /** The phone's own sound woke her or hid the request: nothing was asked after a wake during media. */
    static void nothingAsked(Context c) {
        if (!mediaAtWake) return;
        mediaAtWake = false;
        SharedPreferences p = c.getApplicationContext().getSharedPreferences(PREFS, Context.MODE_PRIVATE);
        long now = System.currentTimeMillis(), since = p.getLong("media_trouble_since", 0);
        boolean fresh = now - since > DAY || now < since;
        p.edit().putLong("media_trouble_since", fresh ? now : since)
                .putInt("media_trouble", fresh ? 1 : p.getInt("media_trouble", 0) + 1).apply();
        log(c, "woken with media playing and nothing asked");
    }

    private static final long DAY = 24 * 3_600_000L;

    /**
     * haley/sound_removal: three such wakes within a day, and she suggests this switch once
     * (owner, Dec 12). Left unanswered, not again for a week; after a no, a month; after two, never.
     */
    public static void register(Context c, io.flutter.plugin.common.BinaryMessenger messenger) {
        new io.flutter.plugin.common.MethodChannel(messenger, "haley/sound_removal").setMethodCallHandler((call, result) -> {
            SharedPreferences p = c.getApplicationContext().getSharedPreferences(PREFS, Context.MODE_PRIVATE);
            long now = System.currentTimeMillis();
            switch (call.method) {
                case "get" -> result.success(on(c));
                case "set" -> { setOn(c, Boolean.TRUE.equals(call.arguments)); result.success(true); }
                case "due" -> {
                    boolean due = !on(c) && Build.VERSION.SDK_INT >= 29 && HaleyApm.available()
                            && p.getInt("media_trouble", 0) >= 3 && now - p.getLong("media_trouble_since", 0) < DAY
                            && p.getInt("media_declined", 0) < 2 && now >= p.getLong("media_ask_after", 0);
                    if (due) p.edit().putLong("media_ask_after", now + 7 * DAY).putInt("media_trouble", 0).apply();
                    // "stays": from Android 14 the casting icon is there for as long as the switch is on.
                    result.success(!due ? "" : Build.VERSION.SDK_INT >= 34 ? "stays" : "playing");
                }
                case "declined" -> {
                    p.edit().putInt("media_declined", p.getInt("media_declined", 0) + 1).putLong("media_ask_after", now + 30 * DAY).apply();
                    result.success(null);
                }
                default -> result.notImplemented();
            }
        });
    }

    /** Android's question, from a screen of Haley's. */
    static void ask(Context c) {
        if (held() || (asking && SystemClock.elapsedRealtime() - askedAt < 60_000) || !on(c)) return;
        try {
            c.startActivity(new Intent(c, Ask.class).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
        } catch (RuntimeException refused) { log(c, "question refused: " + refused.getClass().getSimpleName()); }
    }


    /** Something plays while she listens and the permission is gone: one button in Haley's own notice, not a second one. */
    static void remind(Context c) {
        if (reminded || held() || asking || !on(c)) return;
        if (!HaleyMediaPlaying.now(c)) return;
        reminded = true;
        HaleyBackgroundWakeService.refreshNotice();
    }
    /**
     * The switch is on but no capture session is running (an app restart, an update or Android
     * ended it, and Android 14 wants a new yes each time): the wake notice says so and offers
     * the resume, always, not only while music plays, so the switch is never on and silently
     * doing nothing (Dec 26: on for days, never once running). Haley still never asks by herself.
     */
    static boolean offering(Context c) { return on(c) && !held() && Build.VERSION.SDK_INT >= 29; }
    static PendingIntent question(Context c) {
        return PendingIntent.getActivity(c, 9, new Intent(c, Ask.class).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT);
    }

    static void stop() { HaleyPlaybackSound s = current; if (s != null) s.end("turned off"); }

    static int delayFor(Context c) { Integer d = delays.get(route(c)); return d == null ? 0 : d; }
    static void learned(Context c, int samples) {
        String to = route(c);
        delays.put(to, samples);
        log(c, "held back ms=" + samples * 1000 / HaleyEchoReference.RATE + " output type=" + to.split("#")[0]);
    }

    /** Where media goes now: the kind of output and which one. Only used as a key in memory. */
    private static String route(Context c) {
        try {
            AudioManager audio = c.getSystemService(AudioManager.class);
            if (Build.VERSION.SDK_INT >= 33) {
                List<AudioDeviceInfo> to = audio.getAudioDevicesForAttributes(
                        new AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA).build());
                if (!to.isEmpty()) return to.get(0).getType() + "#" + to.get(0).getAddress();
            }
        } catch (RuntimeException ignored) { }
        return "0#";
    }

    /** Haley's one notice. Android wants a notice while this runs, not a notice of its own. */
    private static Notification notice(Context c) {
        NotificationManager n = c.getSystemService(NotificationManager.class);
        try { n.deleteNotificationChannel("haley_playback_sound"); } catch (RuntimeException inUse) { } // the second banner of earlier builds
        Notification shared = HaleyBackgroundWakeService.sharedNotice();
        if (shared != null) return shared;
        n.createNotificationChannel(new NotificationChannel(HaleyBackgroundWakeService.CHANNEL,
                "Haley background wake", NotificationManager.IMPORTANCE_LOW));
        return new Notification.Builder(c, HaleyBackgroundWakeService.CHANNEL)
                .setSmallIcon(com.privateagent.private_agent.R.drawable.ic_haley)
                .setContentTitle("Haley is keeping the phone's own sound out of her microphone")
                .setContentText("Used only to hear you better. Nothing is saved.").setOngoing(true).build();
    }

    private static void log(Context c, String line) {
        try { HaleyDiagnostics.init(c); HaleyDiagnostics.line("playback sound " + line); } catch (RuntimeException ignored) { }
    }

    /** Android's own question. Whole phone, not one app: one app would leave the others in the microphone. */
    public static final class Ask extends Activity {
        @Override protected void onCreate(Bundle saved) {
            super.onCreate(saved);
            if (Build.VERSION.SDK_INT < 29 || held() || !on(this)) { finish(); return; }
            asking = true;
            askedAt = SystemClock.elapsedRealtime();
            if (saved != null) return;
            MediaProjectionManager m = getSystemService(MediaProjectionManager.class);
            try {
                startActivityForResult(Build.VERSION.SDK_INT >= 34
                        ? m.createScreenCaptureIntent(MediaProjectionConfig.createConfigForDefaultDisplay())
                        : m.createScreenCaptureIntent(), 1);
            } catch (RuntimeException missing) { finish(); }
        }
        @Override protected void onActivityResult(int request, int code, Intent data) {
            super.onActivityResult(request, code, data);
            log(this, "permission given=" + (code == RESULT_OK && data != null));
            if (code == RESULT_OK && data != null && on(this)) {
                try { startForegroundService(new Intent(this, HaleyPlaybackSound.class).putExtra("code", code).putExtra("data", data)); }
                catch (RuntimeException refused) { log(this, "could not start: " + refused.getClass().getSimpleName()); }
            }
            finish();
        }
        @Override protected void onDestroy() { asking = false; super.onDestroy(); }
    }

    private final Object gate = new Object();
    private volatile MediaProjection projection;
    /** Android's yes, kept in memory to open a session again; null where it can be used only once. */
    private volatile Intent grant;
    private int grantCode;
    private volatile boolean ended, playing, speaking;
    private volatile AudioRecord recording;
    private AudioManager audio;
    private final AudioManager.AudioPlaybackCallback players = new AudioManager.AudioPlaybackCallback() {
        @Override public void onPlaybackConfigChanged(List<AudioPlaybackConfiguration> configs) {
            sounding(configs);
            synchronized (gate) { gate.notifyAll(); }
        }
    };

    /** Music, videos and games; not a ring or a notification. Spoken media apart: Haley's own voice is that kind too. */
    private void sounding(List<AudioPlaybackConfiguration> configs) {
        boolean music = false, speech = false;
        for (AudioPlaybackConfiguration c : configs) {
            AudioAttributes what = c.getAudioAttributes();
            int usage = what.getUsage();
            if (usage != AudioAttributes.USAGE_MEDIA && usage != AudioAttributes.USAGE_GAME
                    && usage != AudioAttributes.USAGE_UNKNOWN) continue;
            if (what.getContentType() == AudioAttributes.CONTENT_TYPE_SPEECH) speech = true; else music = true;
        }
        playing = music;
        speaking = speech;
    }

    private final MediaProjection.Callback onEnd = new MediaProjection.Callback() {
        @Override public void onStop() { end("Android ended it"); }
    };

    /** Opens the session; with a yes that can be used again, only for as long as it is needed. */
    private MediaProjection open(Intent data) {
        MediaProjection p = getSystemService(MediaProjectionManager.class).getMediaProjection(grantCode, data);
        p.registerCallback(onEnd, new Handler(Looper.getMainLooper()));
        projection = p;
        return p;
    }

    private void rest() {
        MediaProjection p = projection;
        if (grant == null || p == null) return;
        projection = null;
        p.unregisterCallback(onEnd);
        try { p.stop(); } catch (RuntimeException ignored) { }
    }

    @Override public int onStartCommand(Intent intent, int flags, int id) {
        if (projection != null || grant != null) return START_NOT_STICKY;
        Intent data = intent == null ? null : intent.getParcelableExtra("data");
        try {
            Notification note = notice(this);
            if (Build.VERSION.SDK_INT >= 29) startForeground(HaleyBackgroundWakeService.NOTICE, note, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION);
            else startForeground(HaleyBackgroundWakeService.NOTICE, note);
            if (data == null || !on(this) || checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED)
                throw new SecurityException("No permission");
            Handler main = new Handler(Looper.getMainLooper());
            grantCode = intent.getIntExtra("code", Activity.RESULT_CANCELED);
            if (Build.VERSION.SDK_INT < 34) grant = data; else open(data);
            current = this;
            reminded = false;
            HaleyBackgroundWakeService.refreshNotice();
            audio = getSystemService(AudioManager.class);
            sounding(audio.getActivePlaybackConfigurations());
            audio.registerAudioPlaybackCallback(players, main);
            new Thread(this::capture, "haley-playback-sound").start();
        } catch (RuntimeException failure) {
            log(this, "could not start: " + failure.getClass().getSimpleName() + " " + failure.getMessage());
            end("not started");
        }
        return START_NOT_STICKY;
    }

    private boolean wanted() {
        long now = SystemClock.elapsedRealtime();
        // In a conversation other apps wait, so spoken media is Haley herself, who is taken out without this.
        if (grant != null) return (playing || speaking && now >= alwaysUntil) && now < wantedUntil;
        return now < alwaysUntil || (playing || speaking) && now < wantedUntil;
    }

    @android.annotation.TargetApi(29)
    private void capture() {
        short[] pcm = new short[HaleyEchoReference.RATE / 50];
        int failures = 0;
        while (!ended) {
            synchronized (gate) {
                while (!ended && !wanted()) {
                    try { gate.wait(); } catch (InterruptedException e) { return; }
                }
            }
            AudioRecord record = null;
            try {
                MediaProjection p = projection;
                if (ended) return;
                if (p == null && grant != null) p = open(grant);
                if (p == null) return;
                record = new AudioRecord.Builder()
                        .setAudioFormat(new AudioFormat.Builder().setSampleRate(HaleyEchoReference.RATE)
                                .setChannelMask(AudioFormat.CHANNEL_IN_MONO).setEncoding(AudioFormat.ENCODING_PCM_16BIT).build())
                        .setBufferSizeInBytes(HaleyEchoReference.RATE)
                        .setAudioPlaybackCaptureConfig(new AudioPlaybackCaptureConfiguration.Builder(p)
                                .addMatchingUsage(AudioAttributes.USAGE_MEDIA).addMatchingUsage(AudioAttributes.USAGE_GAME)
                                .addMatchingUsage(AudioAttributes.USAGE_UNKNOWN).build()).build();
                record.startRecording();
                if (record.getRecordingState() != AudioRecord.RECORDSTATE_RECORDING) throw new IllegalStateException("not recording");
                recording = record;
                if (ended) return;
                reference.restart();
                running = true;
                boolean told = false;
                while (!ended && wanted()) {
                    int n = record.read(pcm, 0, pcm.length);
                    if (n < 0) throw new IllegalStateException("read " + n);
                    if (n > 0 && !ended) reference.write(pcm, n, System.nanoTime());
                    if (!told && reference.audible(500)) { told = true; failures = 0; log(this, "captured as the reference"); }
                }
            } catch (RuntimeException failure) {
                log(this, "capture failed: " + failure.getClass().getSimpleName() + " " + failure.getMessage());
                if (++failures >= 5) {
                    new Handler(Looper.getMainLooper()).post(() -> end("capture kept failing"));
                    return;
                }
                SystemClock.sleep(1000L * failures);
            } finally {
                running = false;
                recording = null;
                reference.stop();
                java.util.Arrays.fill(pcm, (short) 0);
                if (record != null) {
                    try { record.stop(); } catch (RuntimeException ignored) { }
                    record.release();
                }
                rest();
            }
        }
    }

    private void end(String why) {
        if (ended) return;
        ended = true;
        running = false;
        AudioRecord r = recording;
        if (r != null) try { r.stop(); } catch (RuntimeException ignored) { } // ends a read in progress
        reference.stop();
        log(this, "ended: " + why);
        if (current == this) current = null;
        synchronized (gate) { gate.notifyAll(); }
        if (audio != null) audio.unregisterAudioPlaybackCallback(players);
        MediaProjection p = projection;
        projection = null;
        grant = null;
        if (p != null) try { p.stop(); } catch (RuntimeException ignored) { }
        stopForeground(STOP_FOREGROUND_REMOVE);
        stopSelf();
        HaleyBackgroundWakeService.refreshNotice();
    }

    @Override public void onDestroy() { end("service ended"); super.onDestroy(); }
    @Override public IBinder onBind(Intent ignored) { return null; }
}
