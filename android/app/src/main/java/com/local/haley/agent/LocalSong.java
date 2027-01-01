package com.local.haley.agent;

import android.app.ActivityManager;
import android.content.Context;
import android.content.Intent;
import android.os.Process;
import android.os.StatFs;
import java.io.File;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.List;
import java.util.function.Consumer;
import org.json.JSONException;
import org.json.JSONObject;

/**
 * Offline songs with sung words: ACE-Step 1.5 (acestep.cpp, MIT) through libhaley_song.so.
 *
 * The four model files live outside the APK in Haley's own storage,
 * Android/data/&lt;package&gt;/files/models/ace-step-1.5/, and are used only after their size and
 * SHA-256 match the published files (checked once, then remembered like the chat models).
 *
 * The engine runs in its own ":song" process (HaleySongService). Upstream acestep.cpp exits the
 * process when a model fails to load, and a song needs several GB of memory, so a failure or a
 * stop can only ever end that process, never Haley. This class is the main-process side: it
 * writes the request, starts the service, follows its progress file and kills the process to stop.
 */
final class LocalSong {
    private final String progressJobId;

    LocalSong() { this(null); }
    LocalSong(String progressJobId) { this.progressJobId = progressJobId; }
    static final String DIR = "models/ace-step-1.5";
    /** The song planner: the 4B one is used when it is on the phone (owner, Dec 10); the
     *  1.7B one stays a supported choice and is used when only it is there. */
    static final String LM_LARGE = "acestep-5Hz-lm-4B-Q8_0.gguf";
    static final String LM_MEDIUM = "acestep-5Hz-lm-1.7B-Q8_0.gguf";
    static final String DIT = "acestep-v15-turbo-Q4_K_M.gguf";
    private static final ChatModel.Known PLANNER_LARGE = new ChatModel.Known(DIR, LM_LARGE, 4_457_323_648L,
            "972f91147a167f0c041f1b158d67985a82c0f6a852e68cdf70e46030cf08b1bc", ChatModel.Format.CHATML);
    private static final ChatModel.Known PLANNER_MEDIUM = new ChatModel.Known(DIR, LM_MEDIUM, 1_975_837_568L,
            "726f99a82f050b32ebc5c5e36acaa9d7acd06bfe5e579a62b00e0d0d6d0b7ec6", ChatModel.Format.CHATML);
    private static final ChatModel.Known[] SHARED = {
        new ChatModel.Known(DIR, "Qwen3-Embedding-0.6B-Q8_0.gguf", 784_144_960L,
            "972f23255e46adfe744a0eb9a0039f3c63988f65753b0968d776e8b27168c321", ChatModel.Format.CHATML),
        new ChatModel.Known(DIR, DIT, 1_445_710_272L,
            "55b4d8514850f3d0f82536f37e99673aaf48df802b5ae5b153eea32a2e2daa5e", ChatModel.Format.CHATML),
        new ChatModel.Known(DIR, "vae-BF16.gguf", 337_420_928L,
            "0599862ac5d15cd308e1d2e368373aea6c02e25ebd1737ad4a4562a0901b0ef8", ChatModel.Format.CHATML),
    };

    private static boolean has(File dir, ChatModel.Known k) {
        File f = dir == null ? null : new File(dir, k.file());
        return f != null && f.isFile() && f.length() == k.size();
    }

    /** The planner in use: the large one when present, else the medium one when present, else
     *  the large one (so the setup message asks for it). */
    static ChatModel.Known planner(Context c) {
        File dir = modelDir(c);
        // The order under Songs in Model selection decides between those that are here.
        if ("ace-step-1.7b".equals(HaleyModelCatalog.firstHere(c, HaleyModelCatalog.SONG)) && has(dir, PLANNER_MEDIUM)) return PLANNER_MEDIUM;
        return has(dir, PLANNER_LARGE) || !has(dir, PLANNER_MEDIUM) ? PLANNER_LARGE : PLANNER_MEDIUM;
    }

    private static ChatModel.Known[] files(Context c) {
        return new ChatModel.Known[] {SHARED[0], planner(c), SHARED[1], SHARED[2]};
    }
    static final int MIN_SECONDS = 10, MAX_SECONDS = 240;
    private static final long TIMEOUT_MS = 45L * 60 * 1000;

    final long id = LocalChat.JOBS.incrementAndGet();
    volatile boolean stopped;
    private volatile Context context;

    // ------------------------------------------------------------ engine side (":song" only)

    private static native int lmNative(String[] args);
    private static native int synthNative(String[] args);

    static int runLm(String models, String request) throws IOException {
        HaleyEngines.need("haley_song");
        return lmNative(new String[] {"--models", models, "--request", request});
    }

    static int runSynth(String models, String request) throws IOException {
        HaleyEngines.need("haley_song");
        return synthNative(new String[] {"--models", models, "--request", request});
    }

    // ------------------------------------------------------------ models

    static File modelDir(Context c) {
        File base = c.getExternalFilesDir(null);
        return base == null ? null : new File(base, DIR);
    }

    /** Cheap check, no hashing: every file present with its published size. */
    static boolean modelsPresent(Context c) {
        File dir = modelDir(c);
        if (dir == null) return false;
        for (ChatModel.Known k : files(c)) {
            File f = new File(dir, k.file());
            if (!f.isFile() || f.length() != k.size()) return false;
        }
        return true;
    }

    /** Which files are still missing, by name, for an honest setup message. */
    static String missing(Context c) {
        File dir = modelDir(c);
        StringBuilder out = new StringBuilder();
        for (ChatModel.Known k : files(c)) {
            File f = dir == null ? null : new File(dir, k.file());
            if (f == null || !f.isFile() || f.length() != k.size()) out.append(out.length() == 0 ? "" : ", ")
                    .append(k == PLANNER_LARGE ? k.file() + " (or the smaller " + LM_MEDIUM + ")" : k.file());
        }
        return out.toString();
    }

    private static void verify(Context c, Consumer<String> stage) throws IOException {
        File dir = modelDir(c);
        for (ChatModel.Known k : files(c)) {
            File f = new File(dir, k.file());
            File stamp = new File(c.getNoBackupFilesDir(), k.file() + ".verified");
            String expected = f.length() + ":" + f.lastModified();
            if (stamp.isFile() && expected.equals(new String(Files.readAllBytes(stamp.toPath()), StandardCharsets.UTF_8))) continue;
            stage.accept("Checking the song model " + k.file() + " (once)...");
            if (!k.hash().equals(ChatModel.sha256(f, p -> {}))) {
                File aside = new File(dir, k.file() + ".rejected");
                if (!f.renameTo(aside)) f.delete();
                stamp.delete();
                throw new IOException("The song model " + k.file() + " did not verify and was set aside.");
            }
            Files.write(stamp.toPath(), expected.getBytes(StandardCharsets.UTF_8));
        }
    }

    // ------------------------------------------------------------ main-process side

    /**
     * Makes one song and returns its WAV in Haley's cache. [caption] is the style; [lyrics] are the
     * words to sing, empty to let
     * the song planner write them, or "[Instrumental]" for no singing.
     */
    private static final java.util.regex.Pattern SINGING = java.util.regex.Pattern.compile(
            "\\b(?:vocals?|voices?|singers?|singing|sung|sings?|rap(?:ped|per)?|choir|duet)\\b", java.util.regex.Pattern.CASE_INSENSITIVE);

    /** A song with words wanted but none given says so in its style too, so the planner never settles on an instrumental. */
    static String sungCaption(String caption, String lyrics) {
        return lyrics.trim().isEmpty() && !SINGING.matcher(caption).find() ? caption + ", with sung lead vocals and lyrics" : caption;
    }

    private static final java.util.regex.Pattern TONGUE = java.util.regex.Pattern.compile("\\bin ([a-z]+)", java.util.regex.Pattern.CASE_INSENSITIVE);

    /**
     * The language to sing in when the planner writes the words: the one asked for ("a song in Spanish"),
     * else the phone's. Left open, the planner picked Portuguese for an English request (Dec 12).
     * Words the owner gave are sung as they are.
     */
    static String tongue(String caption, String lyrics) {
        if (!lyrics.trim().isEmpty()) return "";
        java.util.regex.Matcher m = TONGUE.matcher(caption);
        while (m.find()) for (String code : java.util.Locale.getISOLanguages())
            if (new java.util.Locale(code).getDisplayLanguage(java.util.Locale.ENGLISH).equalsIgnoreCase(m.group(1))) return code;
        return java.util.Locale.getDefault().getLanguage();
    }

    File generate(Context c, String caption, String lyrics, int seconds, int seed, Consumer<String> stage) throws Exception {
        context = c.getApplicationContext();
        if (caption.trim().isEmpty() || seconds < MIN_SECONDS || seconds > MAX_SECONDS) {
            throw new IOException("Describe the song and pick a length between 10 seconds and 4 minutes.");
        }
        String songModel = planner(c) == PLANNER_LARGE ? "ace-step-4b" : "ace-step-1.7b";
        HaleyFit.require(c, HaleyModelCatalog.SONG, songModel);
        if (!modelsPresent(c)) throw new IOException(HaleyModelNeed.words(c, HaleyModelCatalog.SONG, songModel,
            HaleyModelOffer.Kind.MISSING, "") + " Missing: " + missing(c));
        if (!LocalChat.claim(c, "song")) throw new IOException(HaleyModelNeed.words(c, HaleyModelCatalog.SONG, songModel, HaleyModelOffer.Kind.BUSY, ""));
        File job = new File(c.getNoBackupFilesDir(), "haley/song-jobs/" + id);
        try {
            verify(c, stage);
            check();
            if (!job.isDirectory() && !job.mkdirs()) throw new IOException("Song work space is not available.");
            if (new StatFs(job.getAbsolutePath()).getAvailableBytes() < 256L * 1024 * 1024) {
                throw new IOException("Not enough free space to make a song.");
            }
            JSONObject req = new JSONObject()
                .put("lm_model", planner(c).file()).put("synth_model", DIT)
                .put("caption", sungCaption(caption.trim(), lyrics))
                // Only missing words require a text planner. Generate mode additionally
                // autoregresses every audio code for the entire song before synthesis.
                .put("lm_mode", "inspire")
                .put("duration", seconds)
                .put("seed", seed).put("lm_seed", seed)
                .put("inference_steps", 8)
                .put("output_format", "wav16");
            String tongue = tongue(caption, lyrics);
            if (!tongue.isEmpty()) req.put("vocal_language", tongue);
            // No words given: the song planner writes them. "[Instrumental]" means no singing.
            if (!lyrics.trim().isEmpty()) req.put("lyrics", lyrics.trim());
            jobStarted = System.currentTimeMillis();
            File request = new File(job, "song.json");
            Files.write(request.toPath(), req.toString().getBytes(StandardCharsets.UTF_8));
            stage.accept("Writing the song offline. This takes several minutes...");
            Intent start = new Intent(c, HaleySongService.class)
                .putExtra(HaleySongService.EXTRA_JOB, job.getAbsolutePath())
                .putExtra("needsLyrics", lyrics.trim().isEmpty())
                .putExtra(HaleySongService.EXTRA_MODELS, modelDir(c).getAbsolutePath());
            try { c.startForegroundService(start); }
            catch (RuntimeException notAllowed) {
                HaleyDiagnostics.init(c);
                HaleyDiagnostics.line("song engine start as running work refused: " + notAllowed.getClass().getSimpleName());
                c.startService(start);
            }
            File status = new File(job, HaleySongService.STATUS);
            File progress = new File(job, HaleySongService.PROGRESS);
            long deadline = System.currentTimeMillis() + TIMEOUT_MS, started = System.currentTimeMillis();
            String lastStage = "";
            long lastMinute = -1;
            try (HaleyProgress bar = HaleyProgress.start(c, "Writing your song", progressJobId)) {
            bar.set(0, 0, "This takes several minutes");
            while (true) {
                check();
                if (status.isFile()) {
                    String s = new String(Files.readAllBytes(status.toPath()), StandardCharsets.UTF_8).trim();
                    HaleyDiagnostics.line("song result " + (s.startsWith("ok ") ? "saved" : "failed")
                            + " after " + (System.currentTimeMillis() - started) + "ms");
                    if (s.startsWith("ok ")) {
                        File wav = new File(s.substring(3));
                        if (!wav.isFile() || wav.length() < 45) throw new IOException("No song was produced.");
                        File out = File.createTempFile("haley-song-", ".wav", c.getCacheDir());
                        Files.copy(wav.toPath(), out.toPath(), java.nio.file.StandardCopyOption.REPLACE_EXISTING);
                        return out;
                    }
                    throw new IOException(s.startsWith("error ") ? s.substring(6) : "The song engine did not finish.");
                }
                if (progress.isFile()) {
                    String p = new String(Files.readAllBytes(progress.toPath()), StandardCharsets.UTF_8).trim();
                    long minute = (System.currentTimeMillis() - started) / 60000;
                    if (!p.equals(lastStage) || minute != lastMinute) {
                        lastStage = p;
                        lastMinute = minute;
                        String message = minute == 0 ? p : p + " " + minute + " min elapsed";
                        stage.accept(message);
                        bar.set(0, 0, message);
                    }
                }
                // The engine process ended without a status: upstream exited on a load failure,
                // or Android ended it for memory.
                if (System.currentTimeMillis() - started > 15_000 && songPid(c) == 0 && !status.isFile()) {
                    throw new IOException("The song engine stopped before finishing. " + HaleyModelNeed.words(c,
                        HaleyModelCatalog.SONG, planner(c) == PLANNER_LARGE ? "ace-step-4b" : "ace-step-1.7b", HaleyModelOffer.Kind.LOW_MEMORY, ""));
                }
                // Every 5 s while planning and rendering: how Android ranks the song process and how
                // much memory the phone has left, so a kill can be placed (Dec 7: killed at 14 s).
                if (System.currentTimeMillis() - lastHealth >= 5000) { lastHealth = System.currentTimeMillis(); health(c); }
                if (System.currentTimeMillis() > deadline) {
                    stop();
                    throw new IOException("The song took too long and was stopped.");
                }
                Thread.sleep(500);
            }
            }
        } catch (JSONException e) {
            throw new IOException("Could not write the song request.");
        } catch (IOException | RuntimeException failed) {
            // The reason a song stopped is otherwise only ever spoken once; keep it for the log.
            try {
                HaleyDiagnostics.init(c);
                File progress = new File(job, HaleySongService.PROGRESS);
                String at = progress.isFile()
                        ? new String(Files.readAllBytes(progress.toPath()), StandardCharsets.UTF_8).trim() : "no stage";
                HaleyDiagnostics.line("song stopped stage=[" + at + "] stoppedByApp=" + stopped + " reason=" + failed.getMessage());
                // Android's own record of how the song process ended (memory, crash, killed by whom).
                ActivityManager am = c.getSystemService(ActivityManager.class);
                if (am != null && android.os.Build.VERSION.SDK_INT >= 30) {
                    for (android.app.ApplicationExitInfo e : am.getHistoricalProcessExitReasons(c.getPackageName(), 0, 8)) {
                        if (!(c.getPackageName() + ":song").equals(e.getProcessName()) || e.getTimestamp() < jobStarted) continue;
                        HaleyDiagnostics.line("song process ended reason=" + e.getReason() + " status=" + e.getStatus() + " importance=" + e.getImportance()
                                + " pssKb=" + e.getPss() + " rssKb=" + e.getRss() + " says=" + e.getDescription());
                    }
                }
            } catch (IOException | RuntimeException ignored) { }
            throw failed;
        } finally {
            try {
                killEngine(c);
                deleteTree(job);
            } finally { LocalChat.releaseSlot(); }
        }
    }

    private long jobStarted;
    private long lastHealth;

    private static void health(Context c) {
        try {
            android.app.ActivityManager am = c.getSystemService(android.app.ActivityManager.class);
            if (am == null) return;
            String rank = "gone";
            java.util.List<android.app.ActivityManager.RunningAppProcessInfo> all = am.getRunningAppProcesses();
            if (all != null) for (android.app.ActivityManager.RunningAppProcessInfo p : all)
                if ((c.getPackageName() + ":song").equals(p.processName)) rank = p.importance + " pid=" + p.pid;
            android.app.ActivityManager.MemoryInfo mem = new android.app.ActivityManager.MemoryInfo();
            am.getMemoryInfo(mem);
            android.os.Debug.MemoryInfo mine = new android.os.Debug.MemoryInfo();
            android.os.Debug.getMemoryInfo(mine);
            HaleyDiagnostics.init(c);
            HaleyDiagnostics.line("song health process=" + rank + " phoneFreeMb=" + mem.availMem / 1048576
                    + " low=" + mem.lowMemory + " mainPssMb=" + mine.getTotalPss() / 1024);
        } catch (RuntimeException unreadable) { }
    }

    void stop() {
        stopped = true;
        Context c = context;
        if (c != null) killEngine(c);
    }

    private void check() throws IOException {
        if (stopped) throw new IOException("Song generation stopped.");
    }

    private static int songPid(Context c) {
        ActivityManager am = c.getSystemService(ActivityManager.class);
        List<ActivityManager.RunningAppProcessInfo> list = am == null ? null : am.getRunningAppProcesses();
        if (list == null) return 0;
        String name = c.getPackageName() + ":song";
        for (ActivityManager.RunningAppProcessInfo p : list) if (name.equals(p.processName)) return p.pid;
        return 0;
    }

    private static void killEngine(Context c) {
        int pid = songPid(c);
        if (pid != 0 && pid != Process.myPid()) Process.killProcess(pid);
    }

    private static void deleteTree(File f) {
        File[] kids = f.listFiles();
        if (kids != null) for (File k : kids) deleteTree(k);
        f.delete();
    }
}
