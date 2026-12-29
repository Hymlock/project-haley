package com.local.haley.agent;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.Service;
import android.content.pm.ServiceInfo;
import android.os.Build;
import android.content.Intent;
import android.os.IBinder;
import android.os.Process;
import java.io.File;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.StandardCopyOption;

/**
 * Runs one ACE-Step song in the ":song" process (see LocalSong). When lyrics are missing, ace-lm turns the request
 * into a lyric plan. Supplied lyrics and instrumentals go straight to synthesis. Progress
 * and the result are written as small files in the job folder; the process always ends after one
 * job so the models' memory goes back to the phone.
 */
public final class HaleySongService extends Service {
    static final String EXTRA_JOB = "job", EXTRA_MODELS = "models";
    static final String STATUS = "status.txt", PROGRESS = "progress.txt", CHANNEL = "haley_song";
    private static final int NOTE = 7311;

    @Override public IBinder onBind(Intent intent) { return null; }

    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        String job = intent == null ? null : intent.getStringExtra(EXTRA_JOB);
        String models = intent == null ? null : intent.getStringExtra(EXTRA_MODELS);
        if (job == null || models == null || !job.startsWith(getNoBackupFilesDir().getAbsolutePath())) {
            stopSelf();
            return START_NOT_STICKY;
        }
        // A song takes minutes and several GB: as a plain background process Android ends it to
        // free memory, most of all when Haley is not on the screen. Shown as running work it stays.
        try {
            NotificationManager nm = getSystemService(NotificationManager.class);
            if (nm != null && nm.getNotificationChannel(CHANNEL) == null)
                nm.createNotificationChannel(new NotificationChannel(CHANNEL, "Haley making songs", NotificationManager.IMPORTANCE_LOW));
            Notification n = new Notification.Builder(this, CHANNEL).setSmallIcon(com.privateagent.private_agent.R.drawable.ic_haley)
                    .setContentTitle("Haley is making your song").setOngoing(true).build();
            if (Build.VERSION.SDK_INT >= 34) startForeground(NOTE, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE);
            else startForeground(NOTE, n);
        } catch (RuntimeException notAllowed) {
            HaleyDiagnostics.init(this);
            HaleyDiagnostics.line("song engine not kept as running work: " + notAllowed.getClass().getSimpleName() + " " + notAllowed.getMessage());
        }
        HaleyDiagnostics.init(this);
        HaleyDiagnostics.line("song engine started pid=" + Process.myPid());
        boolean needsLyrics = intent.getBooleanExtra("needsLyrics", true);
        new Thread(() -> run(new File(job), models, needsLyrics), "haley-song").start();
        return START_NOT_STICKY;
    }

    private void run(File job, String models, boolean needsLyrics) {
        try {
            File request = new File(job, "song.json");
            File planned = request;
            if (needsLyrics) {
                write(job, PROGRESS, "Writing the lyrics...");
                int status = LocalSong.runLm(models, request.getAbsolutePath());
                if (status != 0) throw new Exception("The song planner stopped with status " + status + ".");
                planned = new File(job, "song0.json");
                if (!planned.isFile()) throw new Exception("The song planner wrote nothing.");
                // Keep the requested duration and explicit language even if inspiration rewrote them.
                org.json.JSONObject plan = new org.json.JSONObject(new String(Files.readAllBytes(planned.toPath()), StandardCharsets.UTF_8));
                org.json.JSONObject original = new org.json.JSONObject(new String(Files.readAllBytes(request.toPath()), StandardCharsets.UTF_8));
                for (String key : new String[]{"duration","vocal_language","synth_model","seed","output_format","inference_steps"})
                    if (original.has(key)) plan.put(key, original.get(key));
                if (plan.optString("lyrics").trim().isEmpty()) throw new Exception("The planner did not write lyrics.");
                write(job, planned.getName(), plan.toString());
            }
            write(job, PROGRESS, "Singing and playing the song...");
            if (LocalSong.runSynth(models, planned.getAbsolutePath()) != 0) throw new Exception("The song renderer did not finish.");
            File wav = null;
            File[] files = job.listFiles();
            if (files != null) for (File f : files) if (f.getName().endsWith(".wav")) wav = f;
            if (wav == null) throw new Exception("The song renderer wrote no audio.");
            write(job, STATUS, "ok " + wav.getAbsolutePath());
        } catch (Throwable e) {
            try { write(job, STATUS, "error " + (e.getMessage() == null ? "The song engine failed." : e.getMessage())); }
            catch (Exception ignored) { }
        } finally {
            stopSelf();
            Process.killProcess(Process.myPid());
        }
    }

    private static void write(File job, String name, String text) throws Exception {
        File tmp = new File(job, name + ".tmp");
        Files.write(tmp.toPath(), text.getBytes(StandardCharsets.UTF_8));
        Files.move(tmp.toPath(), new File(job, name).toPath(), StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING);
    }
}
