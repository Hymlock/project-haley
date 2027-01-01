package com.local.haley.agent;

import android.app.Application;
import android.app.Service;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.content.ServiceConnection;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.HandlerThread;
import android.os.IBinder;
import android.os.Message;
import android.os.Messenger;
import android.os.PowerManager;
import android.os.RemoteException;

import java.io.File;
import java.io.IOException;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicLong;

/**
 * Haley's chat model in its own process, ":model" (owner, Dec 30: "I need Haley to be able to use
 * as much memory as it needs", and she must work "like an actual background assistant, so it can't
 * block other apps at all").
 *
 * The model is loaded on the processor in that process and kept there. When the phone needs the
 * memory back, only that process goes: Haley herself (wake, screen control, the assistant) keeps
 * running, says nothing about it, and the next answer loads the model again. On the owner's
 * RedMagic the kept copy started answering in 0.8 s against 24 s for a fresh load, and held
 * 15 minutes locked and unplugged without being closed.
 *
 * Every chat path goes through here: the chat screen, the wake panel, writing tools and warm-up.
 * The task planner stays in the main process. Turned off (prefs haley_model_host "on"), Haley
 * answers in her own process as before, releasing the model when she leaves the screen.
 */
public final class HaleyModelHost extends Service {

    // ---- which way ---------------------------------------------------------------------

    private static volatile Boolean inModelProcess;

    /** This process's name, on every Android version (getProcessName came with Android 9). */
    public static String processName() {
        if (Build.VERSION.SDK_INT >= 28) return Application.getProcessName();
        try (java.io.FileInputStream in = new java.io.FileInputStream("/proc/self/cmdline")) {
            byte[] b = new byte[256];
            int n = in.read(b), end = 0;
            while (end < n && b[end] != 0) end++;
            return new String(b, 0, Math.max(0, end), java.nio.charset.StandardCharsets.UTF_8);
        } catch (IOException unreadable) { return ""; }
    }

    /** True in the ":model" process itself. */
    static boolean here() {
        Boolean known = inModelProcess;
        if (known == null) {
            String name = processName();
            inModelProcess = known = name != null && name.endsWith(":model");
        }
        return known;
    }

    /** Whether a chat call made in Haley's main process goes to the model process. */
    static boolean forward(Context c) {
        if (LocalChat.inHost || here()) return false;
        Context app = c.getApplicationContext();
        return app.getSharedPreferences("haley_model_host", Context.MODE_PRIVATE).getBoolean("on", true);
    }

    // ---- the service, in ":model" --------------------------------------------------------

    static final int CALL = 1, CANCEL = 2, FREE = 3;
    static final int DONE = 10, PIECE = 11, PROGRESS = 12, RESTED = 13;

    /** Who made the last call: told when the model has rested (see Client.restedSizeRecorded). */
    private static volatile Messenger lastCaller;

    /** Called here, in ":model", once the model's pages were let go. */
    static void rested() { send(lastCaller, RESTED, b -> { }); }

    private final ExecutorService worker = Executors.newSingleThreadExecutor(r -> new Thread(r, "haley-model-host"));
    private final Map<Long, LocalChat> running = new ConcurrentHashMap<>();
    private HandlerThread thread;
    private Messenger messenger;

    @Override public void onCreate() {
        super.onCreate();
        LocalChat.inHost = true;
        HaleyDiagnostics.init(this);
        HaleyDiagnostics.line("model process started");
        thread = new HandlerThread("haley-model-calls");
        thread.start();
        messenger = new Messenger(new Handler(thread.getLooper(), this::handle));
    }

    @Override public IBinder onBind(Intent intent) { return messenger.getBinder(); }

    @Override public void onDestroy() {
        LocalChat.releaseNow();
        if (thread != null) thread.quitSafely();
        super.onDestroy();
    }

    /**
     * Other apps come first: when the phone runs short of memory the model is let go here, before
     * Android has to close anything else for it. It loads again for the next answer.
     */
    @Override public void onTrimMemory(int level) {
        super.onTrimMemory(level);
        if (level == TRIM_MEMORY_RUNNING_LOW || level == TRIM_MEMORY_RUNNING_CRITICAL || level >= TRIM_MEMORY_MODERATE) {
            if (!LocalChat.slotBusy()) {
                HaleyDiagnostics.line("model let go: the phone is short of memory (level " + level + ")");
                worker.execute(LocalChat::releaseNow);
            }
        }
    }

    @Override public void onLowMemory() { onTrimMemory(TRIM_MEMORY_COMPLETE); }

    private boolean handle(Message m) {
        Bundle in = m.getData();
        long token = in.getLong("token");
        switch (m.what) {
            case CANCEL: {
                LocalChat job = running.get(token);
                if (job != null) job.stop();
                LocalChat.stopPagesIn(); // a read-in for it ends too
                return true;
            }
            case FREE: {
                final Messenger reply = m.replyTo;
                // A bigger job needs the memory now: what the model is doing here stops (a call
                // queued behind another kept the model in memory while the picture model loaded,
                // and the phone killed both, Dec 30 11:49 PM). The release waits for the engine to
                // be free, on its own thread, so it is never queued behind those calls.
                for (LocalChat job : running.values()) job.stop();
                try { LocalChat.cancelAllNative(); } catch (UnsatisfiedLinkError olderEngine) { }
                Thread t = new Thread(() -> {
                    LocalChat.releaseNow(); // gone before the reply, not only scheduled
                    send(reply, DONE, b -> { b.putLong("token", token); b.putBoolean("resident", false); });
                }, "haley-model-free");
                t.start();
                return true;
            }
            case CALL: {
                final Messenger reply = m.replyTo;
                if (reply != null) lastCaller = reply;
                final LocalChat job = new LocalChat();
                running.put(token, job);
                worker.execute(() -> run(job, token, in, reply));
                return true;
            }
            default:
                return false;
        }
    }

    @SuppressWarnings("unchecked")
    private void run(LocalChat job, long token, Bundle in, Messenger reply) {
        Bundle out = new Bundle();
        out.putLong("token", token);
        // The processor must stay awake while she answers: with the screen off and no wake lock the
        // phone dozes between bursts, and a kept model wrote 31 words in 285 s (RedMagic, Dec 30,
        // 7:43 PM). Held only for the answer, never while the model just waits.
        PowerManager pm = getSystemService(PowerManager.class);
        PowerManager.WakeLock awake = pm == null ? null : pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "haley:answer");
        try {
            if (awake != null) awake.acquire(10 * 60_000L);
            // Settings live in files both processes keep a copy of: read them again from disk, so the
            // owner's model pick or context size made in Haley counts here at once (review Dec 30).
            for (String name : new String[]{"FlutterSharedPreferences", "haley_engine", "haley_chat_model", "haley_models", "haley_own_models"})
                getSharedPreferences(name, MODE_MULTI_PROCESS);
            String op = in.getString("op", "");
            ChatModel.Format format = in.containsKey("format") ? ChatModel.Format.valueOf(in.getString("format")) : null;
            List<String[]> turns = (List<String[]>) in.getSerializable("turns");
            List<String[]> fallback = (List<String[]>) in.getSerializable("fallback");
            String text;
            // After a rest its pages are read back in order first: left to the answer, they came
            // back one small piece at a time and a short reply crawled for 3 minutes (Dec 31 12:08 PM).
            // Not before a call that frees or replaces the chat model (writing, a picked model).
            boolean replaces = "writing".equals(op) || "answer".equals(op) && in.getString("selected") != null;
            if (!"warm".equals(op) && !"rephrase".equals(op) && !replaces) LocalChat.beforeHostCall(this, job);
            switch (op) {
                case "warm":
                    out.putBoolean("warm", job.warm(this));
                    text = null;
                    break;
                case "turns":
                    text = job.answerTurns(this, format, turns, fallback);
                    break;
                case "full":
                    text = job.answerInFull(this, turns, fallback, words -> {
                        send(reply, PIECE, b -> { b.putLong("token", token); b.putString("words", words); });
                        return !job.wasStopped();
                    });
                    break;
                case "writing":
                    text = job.answerCompleteWriting(this, format, turns);
                    break;
                case "rephrase":
                    text = job.rephrase(this, in.getString("prompt"));
                    break;
                case "answer": {
                    String selected = in.getString("selected");
                    text = job.answer(this, in.getString("text"), in.getString("source"), in.getString("excerpt"),
                            selected == null ? null : new File(selected),
                            p -> send(reply, PROGRESS, b -> { b.putLong("token", token); b.putInt("p", p); }));
                    break;
                }
                default:
                    throw new IOException("Unknown model call " + op);
            }
            out.putString("text", text);
            out.putBoolean("stopped", job.wasStopped());
            LocalChat.Timing t = LocalChat.lastTiming;
            if (t != null) out.putLongArray("timing", new long[]{t.provisionMs, t.nativeMs, t.promptChars, t.replyChars});
        } catch (LocalChat.NoChatException e) {
            out.putString("noChat", e.getMessage());
        } catch (Throwable e) {
            out.putString("error", e.getMessage() == null ? e.getClass().getSimpleName() : e.getMessage());
            out.putBoolean("stopped", job.wasStopped());
        } finally {
            running.remove(token);
            if (awake != null && awake.isHeld()) awake.release();
            // Every call, failed or stopped too, puts the rest a minute after it: a failed one held
            // 5.4 GB and the phone's guard killed it (Dec 31 12:27 PM).
            LocalChat.afterHostCall();
        }
        out.putBoolean("resident", LocalChat.chatResident);
        out.putString("residentId", LocalChat.verifiedResidentModel());
        send(reply, DONE, b -> b.putAll(out));
    }

    private interface Fill { void into(Bundle b); }

    private static void send(Messenger to, int what, Fill fill) {
        if (to == null) return;
        Message m = Message.obtain(null, what);
        Bundle b = new Bundle();
        fill.into(b);
        m.setData(b);
        try { to.send(m); } catch (RemoteException gone) { /* the caller has gone; the answer is dropped */ }
    }

    // ---- the caller, in Haley's main process -------------------------------------------------

    static final class Client {
        private Client() {}

        private static final AtomicLong TOKENS = new AtomicLong();
        private static final Object LOCK = new Object();
        private static Messenger host;
        private static boolean binding;
        private static Context app;
        private static final HandlerThread REPLIES = new HandlerThread("haley-model-replies");
        private static Handler replies;
        private static final Map<Long, Call> calls = new ConcurrentHashMap<>();

        private static final class Call {
            final CountDownLatch done = new CountDownLatch(1);
            volatile Bundle result;
            HaleyLongAnswer.Piece piece;
            java.util.function.IntConsumer progress;
            LocalChat job;
            volatile boolean said; // a piece was spoken: never start the answer again
        }

        private static final ServiceConnection CONNECTION = new ServiceConnection() {
            @Override public void onServiceConnected(ComponentName name, IBinder binder) {
                synchronized (LOCK) { host = new Messenger(binder); binding = false; LOCK.notifyAll(); }
            }
            @Override public void onServiceDisconnected(ComponentName name) {
                // Android took the model process back (memory). Calls in flight end and are tried
                // once more; Haley says nothing about it. The binding stays, so it comes back.
                synchronized (LOCK) { host = null; }
                LocalChat.mirror(false, null);
                HaleyDiagnostics.line("model process closed by the phone; it loads again when needed");
                for (Call c : calls.values()) c.done.countDown();
            }
            @Override public void onBindingDied(ComponentName name) {
                synchronized (LOCK) {
                    host = null; binding = false;
                    try { app.unbindService(this); } catch (RuntimeException ignored) { }
                }
                for (Call c : calls.values()) c.done.countDown();
            }
        };

        private static Messenger connect(Context c) throws IOException {
            // The connection is delivered on the main thread: waiting for it there would never end.
            if (android.os.Looper.myLooper() == android.os.Looper.getMainLooper())
                throw new IOException("The offline model is not called from the main thread.");
            synchronized (LOCK) {
                if (app == null) {
                    app = c.getApplicationContext();
                    REPLIES.start();
                    replies = new Handler(REPLIES.getLooper(), Client::reply);
                }
                if (host != null) return host;
                if (!binding) {
                    int flags = Context.BIND_AUTO_CREATE;
                    // Below the apps the owner can see or hear: a game in front comes first.
                    if (Build.VERSION.SDK_INT >= 29) flags |= Context.BIND_NOT_PERCEPTIBLE;
                    binding = app.bindService(new Intent(app, HaleyModelHost.class), CONNECTION, flags);
                    if (!binding) throw new IOException("The model process could not start.");
                }
                long until = System.currentTimeMillis() + 15_000;
                while (host == null) {
                    long left = until - System.currentTimeMillis();
                    if (left <= 0) throw new IOException("The model process did not start in time.");
                    try { LOCK.wait(left); } catch (InterruptedException e) { Thread.currentThread().interrupt(); throw new IOException("Stopped"); }
                }
                return host;
            }
        }

        private static boolean reply(Message m) {
            if (m.what == RESTED) { restedSizeRecorded(); return true; }
            Bundle b = m.getData();
            Call c = calls.get(b.getLong("token"));
            if (c == null) return true;
            switch (m.what) {
                case PIECE:
                    c.said = true;
                    if (c.piece != null && !c.piece.say(b.getString("words", ""))) cancel(c.job);
                    return true;
                case PROGRESS:
                    if (c.progress != null) c.progress.accept(b.getInt("p"));
                    return true;
                case DONE:
                    c.result = b;
                    c.done.countDown();
                    return true;
                default:
                    return false;
            }
        }

        /**
         * The phone's own memory guard (ZTE DefendManagerService, every 5 minutes) closes a process
         * out of sight whose size, as Android last recorded it, was over 3.2 GB at two checks in a
         * row. Android records a process's size again only once its next reading is due (about a
         * minute for the model process) and something then recomputes its standing; with the screen
         * off nothing did, and the resting model (0.4 GB) still stood at its answer-time 6 GB until
         * the guard closed it, 16 minutes after the screen went off (Dec 31 8:17 PM, read from the
         * phone's system code). Measured Jan 1: recorded 6.0 GB until the first recompute after the
         * reading was due, then 265 MB. So after a rest Haley binds to it for a few seconds, every
         * two minutes from 90 s on until 11.5 minutes: each binding recomputes its standing, and
         * once the reading is due Android records the rested size, well before the guard's second
         * look (5 to 10 minutes after the rest). A new call stops them. Nothing is loaded or kept
         * by it, and it never starts the process.
         */
        private static final ServiceConnection RECORD = new ServiceConnection() {
            @Override public void onServiceConnected(ComponentName name, IBinder binder) { }
            @Override public void onServiceDisconnected(ComponentName name) { }
        };
        private static boolean recording;
        /** From when the size is first due on, every two minutes, past the guard's second look. */
        static final long[] RECORD_AFTER_MS = {90_000, 210_000, 330_000, 450_000, 570_000, 690_000};
        static final long RECORD_MS = 5_000;
        private static final Object RECORD_TOKEN = new Object();
        static void restedSizeRecorded() {
            Handler h = replies;
            if (h == null) return;
            h.removeCallbacksAndMessages(RECORD_TOKEN); // a later rest starts its own count
            for (long after : RECORD_AFTER_MS) h.postAtTime(Client::recordOnce, RECORD_TOKEN, android.os.SystemClock.uptimeMillis() + after);
        }
        /** A new call needs no record: its answer sets the size anew, and the next rest asks again. */
        static void recordNotNeeded() { Handler h = replies; if (h != null) h.removeCallbacksAndMessages(RECORD_TOKEN); }
        private static void recordOnce() {
            synchronized (LOCK) {
                if (app == null || recording || host == null) return; // not bound: nothing to record
                if (!calls.isEmpty()) return; // an answer is running: it sets the size anew (a rest message still on its way, review Jan 1)
                try {
                    // Flags 0: no BIND_AUTO_CREATE (a closed model process stays closed) and no
                    // BIND_NOT_PERCEPTIBLE, so for these seconds it stands with Haley herself.
                    recording = app.bindService(new Intent(app, HaleyModelHost.class), RECORD, 0);
                } catch (RuntimeException refused) { recording = false; }
                if (!recording) return;
            }
            replies.postDelayed(() -> {
                synchronized (LOCK) {
                    if (!recording) return;
                    recording = false;
                    try { app.unbindService(RECORD); } catch (RuntimeException ignored) { }
                }
            }, RECORD_MS);
        }

        /** Runs one call in the model process and waits for it; once more if the phone closed that process meanwhile. */
        static Bundle call(Context c, LocalChat job, Bundle args, HaleyLongAnswer.Piece piece,
                           java.util.function.IntConsumer progress) throws Exception {
            boolean warmOnly = "warm".equals(args.getString("op"));
            if (!LocalChat.holdSlot(!warmOnly)) {
                if (warmOnly) { Bundle no = new Bundle(); no.putBoolean("warm", false); return no; }
                throw new IOException("Another local model is still running.");
            }
            try {
                LocalChat.releaseOwnCopy();
                return callHeld(c, job, args, piece, progress);
            } finally { LocalChat.releaseSlot(); }
        }

        private static Bundle callHeld(Context c, LocalChat job, Bundle args, HaleyLongAnswer.Piece piece,
                                       java.util.function.IntConsumer progress) throws Exception {
            recordNotNeeded();
            for (int attempt = 0; ; attempt++) {
                Messenger to = connect(c);
                long token = TOKENS.incrementAndGet();
                Call call = new Call();
                call.piece = piece; call.progress = progress; call.job = job;
                calls.put(token, call);
                job.remoteToken = token;
                try {
                    Message m = Message.obtain(null, CALL);
                    Bundle data = new Bundle(args);
                    data.putLong("token", token);
                    m.setData(data);
                    m.replyTo = new Messenger(replies);
                    try { to.send(m); } catch (RemoteException gone) { if (attempt == 0) continue; throw new IOException("Haley's offline model did not finish."); }
                    if (job.wasStopped()) cancel(job);
                    while (!call.done.await(30, TimeUnit.SECONDS)) {
                        if (job.wasStopped()) cancel(job);
                    }
                    Bundle got = call.result;
                    if (got == null) { // the process went away during the answer
                        // Once more from the start, unless part of it was already said aloud.
                        if (attempt == 0 && !job.wasStopped() && !call.said) continue;
                        throw new IOException("Haley's offline model did not finish.");
                    }
                    if (got.getBoolean("stopped")) job.stopped = true;
                    LocalChat.mirror(got.getBoolean("resident"), got.getString("residentId"));
                    long[] t = got.getLongArray("timing");
                    if (t != null) LocalChat.lastTiming = new LocalChat.Timing(t[0], t[1], (int) t[2], (int) t[3]);
                    if (got.containsKey("noChat")) throw new LocalChat.NoChatException(got.getString("noChat"));
                    if (got.containsKey("error")) throw new IOException(got.getString("error"));
                    return got;
                } finally {
                    calls.remove(token);
                    job.remoteToken = 0;
                }
            }
        }

        /** Stops the call [job] is waiting for, in the model process. */
        static void cancel(LocalChat job) {
            long token = job.remoteToken;
            Messenger to = host;
            if (token == 0 || to == null) return;
            Message m = Message.obtain(null, CANCEL);
            Bundle b = new Bundle();
            b.putLong("token", token);
            m.setData(b);
            try { to.send(m); } catch (RemoteException gone) { }
        }

        /**
         * Another model is about to load in this process (the task planner): the kept chat model is
         * let go first, and this waits until it is (at most 10 s), so the two are never in memory together.
         */
        static boolean freeAndWait(Context c) {
            if (LocalChat.inHost) return true; // asked inside the model process: nothing apart from it
            if (android.os.Looper.myLooper() == android.os.Looper.getMainLooper()) { free(); return false; }
            Messenger to = host;
            if (to == null) {
                // Not connected is not freed: after Haley's own process restarted, the model process may
                // still hold the chat model. Only when it is not running at all is nothing there.
                if (!modelProcessRunning(c)) return true;
                try { to = connect(c); } catch (IOException unreachable) { return false; }
            }
            long token = TOKENS.incrementAndGet();
            Call call = new Call();
            calls.put(token, call);
            try {
                Message m = Message.obtain(null, FREE);
                Bundle b = new Bundle();
                b.putLong("token", token);
                m.setData(b);
                m.replyTo = new Messenger(replies);
                to.send(m);
                boolean freed = call.done.await(30, TimeUnit.SECONDS);
                if (freed) LocalChat.mirror(false, null);
                return freed;
            } catch (RemoteException gone) {
                return true; // nothing held there any more
            } catch (InterruptedException stopping) {
                Thread.currentThread().interrupt();
                return false;
            } finally { calls.remove(token); }
        }

        /** Whether Haley's model process is alive now (its own package's processes are visible to it). */
        static boolean modelProcessRunning(Context c) {
            String name = c.getPackageName() + ":model";
            try {
                java.util.List<android.app.ActivityManager.RunningAppProcessInfo> all =
                    c.getSystemService(android.app.ActivityManager.class).getRunningAppProcesses();
                if (all == null) return false;
                for (android.app.ActivityManager.RunningAppProcessInfo p : all) if (name.equals(p.processName)) return true;
                return false;
            } catch (RuntimeException unreadable) { return true; } // not known: treated as there
        }

        /** Another big model needs the memory: the kept chat model is let go (nothing if none is running). */
        static void free() {
            Messenger to = host;
            if (to == null) return;
            try { to.send(Message.obtain(null, FREE)); } catch (RemoteException gone) { }
        }

        static Bundle args(String op) { Bundle b = new Bundle(); b.putString("op", op); return b; }

        static ArrayList<String[]> list(List<String[]> turns) { return turns == null ? null : new ArrayList<>(turns); }
    }
}
