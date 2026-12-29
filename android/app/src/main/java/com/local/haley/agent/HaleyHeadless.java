package com.local.haley.agent;

import android.content.Context;
import android.os.Handler;
import android.os.Looper;

import java.util.Map;
import java.util.function.Consumer;

import io.flutter.FlutterInjector;
import io.flutter.embedding.engine.FlutterEngine;
import io.flutter.embedding.engine.dart.DartExecutor;
import io.flutter.embedding.engine.loader.FlutterLoader;
import io.flutter.plugin.common.MethodChannel;

/**
 * Haley's tools without her screen: a second Flutter engine with no window, owned by the app.
 *
 * Haley's own screen keeps its engine untouched. This one runs the Dart entry point
 * {@code headlessMain}, which answers one owner turn at a time over
 * {@code com.local.haley/headless_turn} using the same Dart services as the app. The wake panel
 * asks it first; when it answers "not handled" (or is not up yet) the panel carries on as before.
 * All calls are on the main thread.
 */
public final class HaleyHeadless {
    private static final String CHANNEL = "com.local.haley/headless_turn";
    private static final long TURN_LIMIT_MS = 20_000;
    /** The most a turn is waited for while its model loads or runs with the card open (two 210 s writes). */
    private static final long MODEL_HOLD_MS = 450_000;
    /** A load and the route after it are two model calls; a gap this short between them is no stall. */
    private static final long MODEL_GAP_MS = 2_000;
    /** The newest turn sent to this engine: an older turn's timer never waits on the newer one's model. */
    private static volatile long currentTurn;
    /**
     * Turn {@code token} is still the newest, the card is open, and the chat model is loading, or a
     * model call that is no long job (picture, sound, song) is running or has just ended: the turn
     * has not stalled. Long jobs keep their "still working" line.
     */
    static boolean modelStillComing(long token) {
        return token == currentTurn && HaleyAssistantSessionService.windowUp()
                && (LocalChat.warming || !jobRunning()
                    && (LocalChat.modelBusy() || LocalChat.sinceModelReleased() < MODEL_GAP_MS));
    }
    private static FlutterEngine engine;
    private static MethodChannel port;
    private static boolean ready;
    private static Context appContext;
    private static final String NEWS_CHANNEL = "haley_results";
    /** Results get their own notice id (the song's running notice is 7311); each result its own tag. */
    private static final int NEWS_ID = 7313;
    /** The panel was opened only to show a finished result. */
    static final String SHOW_RESULT = "haley_show_result";
    private static volatile Map<String, Object> toShow;

    /** The result the next panel opening shows on its card. */
    static void showNext(Map<String, Object> news) { toShow = news; }

    /** The result to show, handed over once. */
    static Map<String, Object> takeToShow() {
        Map<String, Object> news = toShow;
        toShow = null;
        return news;
    }

    /**
     * Set by whatever shows Haley right now (the wake panel) to say a finished long job itself;
     * when null, or in addition, the result goes to a notification that opens Haley.
     */
    public static volatile Consumer<Map<String, Object>> onNews;

    /** The newest state of each recent run (the queue card's record), oldest first. */
    static final java.util.LinkedHashMap<Long, Map<String, Object>> RUNS = new java.util.LinkedHashMap<>();

    /** A queued job (picture, sound, song, document) is still running. */
    private static int pendingJobs;
    private static boolean studioRecording;

    public static boolean longJobRunning() { return jobRunning() || LocalChat.modelBusy(); }

    /** The same without a model that is only being warmed up. */
    static boolean jobRunning() {
        if (pendingJobs > 0 || studioRecording) return true;
        synchronized (RUNS) {
            for (Map<String, Object> run : RUNS.values()) if (!Boolean.TRUE.equals(run.get("over"))) return true;
        }
        return false;
    }

    private static java.util.List<Map<String, Object>> peers = java.util.Collections.emptyList();

    static java.util.List<Map<String, Object>> runs() {
        synchronized (RUNS) {
            java.util.ArrayList<Map<String, Object>> all = new java.util.ArrayList<>(peers);
            all.addAll(RUNS.values());
            return all;
        }
    }

    @SuppressWarnings("unchecked")
    static void refreshPeerQueue(Runnable changed) {
        MethodChannel channel = port;
        if (channel == null || !ready) return;
        channel.invokeMethod("queueSnapshot", null, new MethodChannel.Result() {
            @Override public void success(Object result) {
                if (channel != port || !(result instanceof java.util.List<?> snapshots)) return;
                synchronized (RUNS) {
                    if (peers.equals(snapshots)) return;
                    peers = (java.util.List<Map<String, Object>>) snapshots;
                }
                changed.run();
            }
            @Override public void notImplemented() {}
            @Override public void error(String code, String message, Object details) {}
        });
    }

    /** Before the words of a turn: asks whether they are several steps or about the queue. */
    static final String STEPS_MARK = "\u0001steps ";

    private HaleyHeadless() {}

    static boolean ready() { return ready; }

    /** The background engine, for the card layer's surface in the wake panel (HaleyCardSurface). */
    static FlutterEngine engine() { return ready ? engine : null; }

    /** The card layer's touch areas, in surface pixels: left, top, right, bottom for each. */
    static volatile Consumer<float[]> onCardAreas;

    /** An All cards command on the card layer (its menu or voice): the wake panel's own cards follow. {act, edge, layout}. */
    static volatile Consumer<Map<String, Object>> onAllCards;
    private static MethodChannel cards;

    /** Puts a picture on the card layer (the same work table as inside Haley). */
    static void showPicture(byte[] png, String label, Consumer<Boolean> done) {
        MethodChannel c = cards;
        if (c == null || !ready) { done.accept(false); return; }
        Map<String, Object> args = new java.util.HashMap<>();
        args.put("bytes", png);
        args.put("label", label == null ? "Picture" : label);
        c.invokeMethod("showPicture", args, new MethodChannel.Result() {
            @Override public void success(Object r) { done.accept(Boolean.TRUE.equals(r)); }
            @Override public void error(String code, String msg, Object details) { done.accept(false); }
            @Override public void notImplemented() { done.accept(false); }
        });
    }

    /** The wake panel's read-back for a one-photo review: {token, words to say}; true when shown. */
    static volatile java.util.function.BiFunction<String, String, Boolean> onPhotoReview;

    /** The panel's answer to that read-back, with its receipt. Only an unlocked yes can approve. */
    static void photoReply(String token, boolean yes) {
        MethodChannel c = cards;
        if (c == null || !ready || token == null) return;
        try { c.invokeMethod("photoReply", Map.of("token", token, "yes", yes && unlockedNow())); }
        catch (RuntimeException ignored) { }
    }

    /** Asks the card layer to send its touch areas again (a surface just attached). */
    static void cardReplay() {
        MethodChannel c = cards;
        if (c != null && ready) c.invokeMethod("replay", null);
    }

    /** Words for the card layer ("close picture 2"); [done] gets what to say, or null when not for it. */
    static void cardWords(String words, Consumer<String> done) {
        MethodChannel c = cards;
        if (c == null || !ready) { done.accept(null); return; }
        // Reading a picture's text or a Files answer can take a while on a slow phone; past that the
        // request ends with a line that says so, and a late answer is dropped (never routed again).
        Consumer<String> once = once(done, CARD_WORDS_WAIT_MS, WAITED);
        c.invokeMethod("words", java.util.Map.of("words", words), new MethodChannel.Result() {
            @Override public void success(Object r) { once.accept(r instanceof String s && !s.isEmpty() ? s : null); }
            @Override public void error(String code, String msg, Object details) { once.accept(null); }
            @Override public void notImplemented() { once.accept(null); }
        });
    }

    /** Said when the card layer has not answered in time: it may still have done it, so check first. */
    static final String WAITED = "That took too long, so I stopped waiting. Check whether it was done before you ask again.";
    static final long CARD_TALK_WAIT_MS = 15_000, CARD_WORDS_WAIT_MS = 60_000;

    /**
     * [done] runs exactly once: with the answer, or with [late] once [waitMs] has passed. A panel
     * request never waits forever for the card layer (an unanswered call left every later request
     * waiting too while any card was open).
     */
    static <T> Consumer<T> once(Consumer<T> done, long waitMs, T late) {
        final java.util.concurrent.atomic.AtomicBoolean over = new java.util.concurrent.atomic.AtomicBoolean();
        final Handler main = new Handler(Looper.getMainLooper());
        final Runnable timeout = () -> { if (over.compareAndSet(false, true)) done.accept(late); };
        main.postDelayed(timeout, waitMs);
        return value -> {
            if (!over.compareAndSet(false, true)) return;
            main.removeCallbacks(timeout);
            done.accept(value);
        };
    }

    /**
     * The card commands, one set for every kind of card (haley_card_talk.dart): gives the words and
     * every open card, and gets {say, panel: what the panel's own cards do}, or null when the words
     * are not wholly about cards.
     */
    static void cardTalk(Map<String, Object> ask, Consumer<Map<?, ?>> done) {
        MethodChannel c = cards;
        if (c == null || !ready) { done.accept(null); return; }
        // No answer in time: the request ends with the line that says so and nothing on the panel
        // moves; it is never passed on, which could do a card command twice.
        Consumer<Map<?, ?>> once = once(done, CARD_TALK_WAIT_MS, Map.of("say", WAITED));
        c.invokeMethod("talk", ask, new MethodChannel.Result() {
            @Override public void success(Object r) { once.accept(r instanceof Map<?, ?> m ? m : null); }
            @Override public void error(String code, String msg, Object details) { once.accept(null); }
            @Override public void notImplemented() { once.accept(null); }
        });
    }

    /**
     * The same, ahead of need: the files are made ready away from the screen thread, which waited
     * 9 seconds for them on a slow phone, and her first card with it (Motorola, Dec 12).
     */
    static void startAhead(Context context) {
        if (engine != null) return;
        try {
            Context app = context.getApplicationContext();
            FlutterLoader loader = FlutterInjector.instance().flutterLoader();
            loader.startInitialization(app);
            loader.ensureInitializationCompleteAsync(app, null, new Handler(Looper.getMainLooper()), () -> start(app));
        } catch (RuntimeException | LinkageError failed) {
            android.util.Log.i("flutter", "[HaleyHeadless] start ahead failed " + failed.getClass().getSimpleName());
        }
    }

    /** Starts the engine if it is not running. Cheap to call again. */
    static void start(Context context) {
        if (engine != null) return;
        try {
            Context app = context.getApplicationContext();
            FlutterLoader loader = FlutterInjector.instance().flutterLoader();
            loader.startInitialization(app);
            loader.ensureInitializationComplete(app, null);
            FlutterEngine made = new FlutterEngine(app);
            MethodChannel channel = new MethodChannel(made.getDartExecutor().getBinaryMessenger(), CHANNEL);
            channel.setMethodCallHandler((call, result) -> {
                if ("announce".equals(call.method)) {
                    if (call.arguments instanceof Map<?, ?> m && "consultPreview".equals(m.get("kind"))) {
                        // A preview belongs only to the original visible turn. It must not reach
                        // the general announcer, a notification or a later wake session.
                        if (m.get("token") instanceof Number n && unlockedNow()) {
                            ConsultPreview listener = consultPreviews.get(n.longValue());
                            if (listener != null) {
                                if (Boolean.TRUE.equals(m.get("started"))) listener.started().run();
                                else if (m.get("text") instanceof String text) listener.words().accept(text);
                            }
                        }
                    } else if (call.arguments instanceof Map<?, ?> m && "office".equals(m.get("kind"))) {
                        // The live document card: answered true only once that exact session is
                        // really on a card (unlocked, approved); never a notification.
                        @SuppressWarnings("unchecked") Map<String, Object> args = (Map<String, Object>) m;
                        showOffice(args, result);
                        return;
                    } else {
                        announce(app, call.arguments instanceof Map ? (Map<String, Object>) call.arguments : null);
                    }
                    result.success(null);
                } else if ("queuePending".equals(call.method) && call.arguments instanceof Number n) {
                    pendingJobs = Math.max(0, n.intValue());
                    result.success(null);
                    if (pendingJobs == 0 && stopWhenDone) {
                        new Handler(Looper.getMainLooper()).post(() -> {
                            if (stopWhenDone && !longJobRunning()) stop();
                        });
                    }
                } else if ("ready".equals(call.method)) {
                    ready = true;
                    if (frontWanted) sendOfficeFront();
                    android.util.Log.i("flutter", "[HaleyHeadless] ready");
                    result.success(null);
                } else result.notImplemented();
            });
            // The card drives the same Office session as Haley's screen (one implementation).
            HaleyOfficeHost.registerHeadless(app, made);
            MethodChannel cardChannel = new MethodChannel(made.getDartExecutor().getBinaryMessenger(), "haley/card_host");
            cardChannel.setMethodCallHandler((call, result) -> {
                if ("areas".equals(call.method) && call.arguments instanceof java.util.List<?> list) {
                    float[] a = new float[list.size()];
                    for (int i = 0; i < a.length; i++) a[i] = list.get(i) instanceof Number n ? n.floatValue() : 0f;
                    Consumer<float[]> to = onCardAreas;
                    if (to != null) to.accept(a);
                    result.success(null);
                } else if ("allCards".equals(call.method) && call.arguments instanceof Map<?, ?> m) {
                    Consumer<Map<String, Object>> to = onAllCards;
                    @SuppressWarnings("unchecked") Map<String, Object> args = (Map<String, Object>) m;
                    if (to != null) to.accept(args);
                    result.success(null);
                } else if ("photoReview".equals(call.method) && call.arguments instanceof Map<?, ?> m) {
                    // The card layer's one-photo review (job 13): the panel reads it back and
                    // keeps its receipt. False when no visible, unlocked panel could show it.
                    java.util.function.BiFunction<String, String, Boolean> to = onPhotoReview;
                    result.success(to != null && m.get("token") instanceof String t && m.get("say") instanceof String s
                            && unlockedNow() && Boolean.TRUE.equals(to.apply(t, s)));
                } else if ("tick".equals(call.method)) {
                    // A card moved one place: this engine has no screen of its own to vibrate through.
                    var v = app.getSystemService(android.os.Vibrator.class);
                    if (v != null && android.os.Build.VERSION.SDK_INT >= 29)
                        v.vibrate(android.os.VibrationEffect.createPredefined(android.os.VibrationEffect.EFFECT_TICK));
                    result.success(null);
                } else result.notImplemented();
            });
            cards = cardChannel;
            // Haley's tool channels that work without a window (see HaleyHeadlessChannels).
            com.privateagent.private_agent.HaleyHeadlessChannels.register(app, made.getDartExecutor().getBinaryMessenger());
            made.getDartExecutor().executeDartEntrypoint(
                    new DartExecutor.DartEntrypoint(loader.findAppBundlePath(), "headlessMain"));
            engine = made;
            port = channel;
            appContext = app;
            android.util.Log.i("flutter", "[HaleyHeadless] started");
        } catch (RuntimeException | LinkageError failed) {
            android.util.Log.i("flutter", "[HaleyHeadless] start failed " + failed.getClass().getSimpleName());
        }
    }

    /** A long job (picture, sound, song) finished: tell the owner without opening Haley. */
    @SuppressWarnings("unchecked")
    private static final long OFFICE_SHOW_TIMEOUT_MS = 10_000L;

    /**
     * Haley asks for the open document on its own card. The card (onNews, kind "office") hosts
     * the session; the answer is true only once a card really shows that session, false when
     * locked, when no card can take it, or after the timeout. Nothing goes to a notification:
     * the title and words of a document never show on a locked phone.
     */
    private static void showOffice(Map<String, Object> news, MethodChannel.Result result) {
        long session = news.get("officeSessionId") instanceof Number n ? n.longValue() : 0L;
        Consumer<Map<String, Object>> card = onNews;
        if (session <= 0 || card == null || !documentMayShowNow() || !String.valueOf(session).equals(news.get("id"))) {
            result.success(false);
            return;
        }
        try { card.accept(news); } catch (RuntimeException e) { result.success(false); return; }
        Handler main = new Handler(Looper.getMainLooper());
        long until = android.os.SystemClock.uptimeMillis() + OFFICE_SHOW_TIMEOUT_MS;
        main.post(new Runnable() {
            @Override public void run() {
                if (!documentMayShowNow()) { result.success(false); return; }
                if (HaleyOfficeHost.cardShows(session)) { result.success(true); return; }
                if (android.os.SystemClock.uptimeMillis() >= until) { result.success(false); return; }
                main.postDelayed(this, 100);
            }
        });
    }

    /**
     * The live document card is in front (true) or hidden, editing by hand, under a menu, locked
     * or gone (false). True reaches Haley only while that exact session really shows on a card.
     */
    private static volatile long frontSession = 0L;
    private static volatile boolean frontWanted = false;

    public static void officeFront(long sessionId, boolean inFront) {
        frontSession = sessionId;
        frontWanted = inFront;
        sendOfficeFront();
    }

    /** Sends the card's front state, rechecked now (also after the engine restarts). */
    private static void sendOfficeFront() {
        long sessionId = frontSession;
        boolean value = frontWanted && sessionId > 0 && documentMayShowNow() && HaleyOfficeHost.cardShows(sessionId);
        new Handler(Looper.getMainLooper()).post(() -> {
            MethodChannel c = port;
            if (c == null) return;
            try { c.invokeMethod("officeFront", value); } catch (RuntimeException ignored) { }
        });
    }

    private static void announce(Context app, Map<String, Object> news) {
        // The queue card's record changed: the wake card shows it (its View queue button and the
        // open card). Only a finished run with something to say goes on to a notification, and
        // only when no card is open to say it.
        if (news != null && "run".equals(news.get("kind"))) {
            Object id = news.get("run") instanceof Map<?, ?> run ? run.get("id") : null;
            if (id instanceof Number n) {
                synchronized (RUNS) {
                    RUNS.put(n.longValue(), news);
                    while (RUNS.size() > 8) RUNS.remove(RUNS.keySet().iterator().next());
                }
            }
            // The last job is over: the see-through screen that kept Haley in front comes down.
            if (Boolean.TRUE.equals(news.get("over"))) {
                new android.os.Handler(android.os.Looper.getMainLooper()).postDelayed(() -> {
                    if (!longJobRunning()) HaleyAssistantSessionService.jobsOver();
                }, 1000);
            }
            if (stopWhenDone && !longJobRunning()) {
                new android.os.Handler(android.os.Looper.getMainLooper()).postDelayed(() -> {
                    if (stopWhenDone && !longJobRunning()) stop();
                }, 5000);
            }
            Consumer<Map<String, Object>> card = onNews;
            if (card != null) {
                try { card.accept(news); } catch (RuntimeException ignored) { }
                return;
            }
            if (!Boolean.TRUE.equals(news.get("over"))) return;
        }
        if (news == null || !(news.get("spoken") instanceof String spoken) || spoken.isEmpty()) return;
        boolean studio = "studio".equals(news.get("kind"));
        if (studio) {
            studioRecording = Boolean.TRUE.equals(news.get("recording"));
            if (!studioRecording && stopWhenDone) {
                new Handler(Looper.getMainLooper()).post(() -> {
                    if (stopWhenDone && !longJobRunning()) stop();
                });
            }
        }
        // A coding project, a studio result or a saved document opens its own card only while
        // unlocked; locked, the notice says only that something is ready (no title, no text).
        boolean code = "code".equals(news.get("kind")) || studio;
        boolean document = "document".equals(news.get("kind")) || "office".equals(news.get("kind"));
        boolean personal = code || document;
        android.app.KeyguardManager keyguard = personal ? app.getSystemService(android.app.KeyguardManager.class) : null;
        boolean mayShow = !personal || (keyguard != null && !keyguard.isKeyguardLocked()
                && (!document || documentMayShowNow()));
        Consumer<Map<String, Object>> panel = onNews;
        if (panel != null && mayShow) {
            try { panel.accept(news); } catch (RuntimeException ignored) { }
        } else if (news.get("kind") instanceof String && news.get("id") instanceof String) {
            // No panel open and the phone unlocked: the finished result opens on its own card by
            // itself, as it does inside Haley. Locked, it waits as a notice (nothing private shows).
            showNext(news);
            android.os.PowerManager power = app.getSystemService(android.os.PowerManager.class);
            if (mayShow && power != null && power.isInteractive() && HaleyAssistantService.showResultSession(app)) return;
            takeToShow();
        }
        try {
            android.app.NotificationManager nm = app.getSystemService(android.app.NotificationManager.class);
            if (nm == null) return;
            if (nm.getNotificationChannel(NEWS_CHANNEL) == null) {
                nm.createNotificationChannel(new android.app.NotificationChannel(NEWS_CHANNEL, "Haley results",
                        android.app.NotificationManager.IMPORTANCE_DEFAULT));
            }
            // The tap opens that exact result on its own card (HaleyResultActivity), not Haley's screen.
            android.content.Intent open = new android.content.Intent(app, HaleyResultActivity.class);
            for (String key : new String[] {"kind", "id", "version", "title"})
                if (news.get(key) instanceof String value) open.putExtra("haley_news_" + key, value);
            String tag = news.get("id") instanceof String id
                    ? (personal ? String.valueOf(news.get("kind")) + ":" + id : id) : "news";
            if (code && news.get("version") instanceof String storage) tag += ":" + storage;
            String notice = document ? "A document is ready." : code ? "A Haley result is ready." : spoken;
            android.app.PendingIntent tap = android.app.PendingIntent.getActivity(app, tag.hashCode(),
                    open.addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK),
                    android.app.PendingIntent.FLAG_IMMUTABLE | android.app.PendingIntent.FLAG_UPDATE_CURRENT);
            android.app.Notification.Builder note = new android.app.Notification.Builder(app, NEWS_CHANNEL)
                    .setSmallIcon(com.privateagent.private_agent.R.drawable.ic_haley)
                    .setContentTitle("Haley")
                    .setContentText(notice)
                    .setStyle(new android.app.Notification.BigTextStyle().bigText(notice))
                    .setAutoCancel(true);
            note.setContentIntent(tap);
            nm.notify(tag, NEWS_ID, note.build());
        } catch (RuntimeException ignored) {
            // Notifications off: the result is still in Generated images or audio.
        }
    }

    private static volatile Map<String, Object> tapped;

    /** Haley was opened by a tap on a result notification: remember which result, once. */
    /**
     * Haley's main screen is exported (launcher and share), so any app could send it these extras
     * and open a chosen editor or review screen (security sweep, Dec 9). Only Haley's own launches
     * carry this token, minted fresh in this process and never written anywhere.
     */
    public static final String NEWS_TOKEN = java.util.UUID.randomUUID().toString();

    public static void tappedFrom(android.content.Intent launch) {
        if (launch == null || launch.getStringExtra("haley_news_kind") == null) return;
        String token = launch.getStringExtra("haley_news_token");
        launch.removeExtra("haley_news_token");
        if (!NEWS_TOKEN.equals(token)) {
            for (String key : new String[] {"kind", "id", "version", "title", "action"}) launch.removeExtra("haley_news_" + key);
            return;
        }
        Map<String, Object> news = new java.util.HashMap<>();
        for (String key : new String[] {"kind", "id", "version", "title", "action"}) {
            String value = launch.getStringExtra("haley_news_" + key);
            if (value != null) news.put(key, value);
            launch.removeExtra("haley_news_" + key);
        }
        tapped = news;
    }

    /** A tapped result is waiting to be handed over. */
    public static boolean hasTapped() { return tapped != null; }

    /** The tapped result, handed over once. */
    public static Map<String, Object> takeTapped() {
        Map<String, Object> news = tapped;
        tapped = null;
        return news;
    }

    /** What is due to be said unasked ({id, spoken, notice, locked}), or null. Waits for an engine still starting. */
    static void remind(Map<String, Object> how, int tries, Consumer<Map<?, ?>> then) {
        MethodChannel channel = port;
        if (channel == null || !ready) {
            if (tries <= 0) { then.accept(null); return; }
            new Handler(Looper.getMainLooper()).postDelayed(() -> remind(how, tries - 1, then), 200);
            return;
        }
        channel.invokeMethod("remind", how, new MethodChannel.Result() {
            @Override public void success(Object r) { then.accept(r instanceof Map<?, ?> m ? m : null); }
            @Override public void error(String code, String message, Object details) { then.accept(null); }
            @Override public void notImplemented() { then.accept(null); }
        });
    }
    /** A notification is only a delivery receipt; it must not authorize a later yes. */
    static void reminded(Object id, String voiceReceipt) {
        MethodChannel channel = port;
        if (channel != null && ready && id instanceof String name) {
            channel.invokeMethod("reminded", voiceReceipt == null ? Map.of("id", name)
                    : Map.of("id", name, "voiceReceipt", voiceReceipt));
        }
    }

    /** Frees the engine (memory pressure, or wake turned off). */
    private static volatile boolean stopWhenDone;

    /**
     * Wake ended: the windowless engine is freed, but never under an accepted job. A picture,
     * sound or song still running finishes and reports first; the engine goes when the last
     * one is over (audit, finding 2).
     */
    static void stopWhenIdle() {
        if (engine == null) return;
        if (longJobRunning()) { stopWhenDone = true; return; }
        stop();
    }

    /** The card layer drawn from this engine, told to let go before the engine ends (HaleyCardSurface). */
    static Runnable cardLetGo;

    static void stop() {
        stopWhenDone = false;
        if (HaleyAway.holdsEngine()) return; // requests from Telegram are taken from here now
        pendingJobs = 0;
        studioRecording = false;
        synchronized (RUNS) { peers = java.util.Collections.emptyList(); }
        // The card layer lets go first: a view left on a destroyed engine shows nothing and breaks later.
        Runnable layer = cardLetGo;
        if (layer != null) layer.run();
        FlutterEngine old = engine;
        engine = null;
        port = null;
        cards = null;
        ready = false;
        HaleyAway.cardGone();
        com.privateagent.private_agent.HaleyHeadlessChannels.release();
        HaleyUndoLog.ONE.forget("card");
        if (old != null) old.destroy();
    }

    /** Said when a turn passes the limit: it may already have acted, so it is never tried again. */
    static final String STILL_WORKING = "Still working on that. I will tell you when it is done.";

    /**
     * Runs one owner turn. {@code done} gets the reply map ({@code handled}, {@code spoken},
     * optional {@code working}), or null when the engine is not up or failed before doing
     * anything, so the panel may route the words itself. It is called exactly once.
     *
     * A turn slower than the limit may already have acted (a macro started, a file kept), so
     * the panel is told {@link #STILL_WORKING} instead of null, and the real answer, when it
     * comes, arrives like a finished long job: to {@link #onNews} and a notification.
     */

    /** The Home card closed, was cancelled or the phone locked: document read-backs waiting
     *  for a yes are dropped, so a later session's "yes" can never confirm them. */
    static void sessionEnded() {
        consultPreviews.clear();
        MethodChannel channel = port;
        if (channel == null || !ready) return;
        HaleyAssistantSessionService.panelLog("session ended: waiting read-backs dropped");
        try { channel.invokeMethod("sessionEnded", ""); } catch (RuntimeException ignored) { }
    }

    /** The card displayed a turn's answer: a document prompt in it ("docAck") becomes
     *  answerable, and only that one, in the session that showed it. A late answer the card
     *  dropped is never acknowledged, so its prompt can never take a later yes. */
    static void delivered(Map<String, Object> result) {
        MethodChannel channel = port;
        Object ack = result == null ? null : result.get("docAck");
        if (channel == null || !ready || !(ack instanceof String token)) return;
        HaleyAssistantSessionService.panelLog("read-back shown " + token);
        try { channel.invokeMethod("delivered", token); } catch (RuntimeException ignored) { }
    }

    /** The phone is unlocked now (the platform's own state; unknown counts as locked). */
    /** Unlocked and the screen on: the only time a document's card, title or words may show. */
    static boolean documentMayShowNow() {
        Context c = appContext;
        android.os.PowerManager power = c == null ? null : c.getSystemService(android.os.PowerManager.class);
        return unlockedNow() && power != null && power.isInteractive();
    }

    static boolean unlockedNow() {
        Context c = appContext;
        android.app.KeyguardManager k = c == null ? null : c.getSystemService(android.app.KeyguardManager.class);
        return k != null && !k.isDeviceLocked() && !k.isKeyguardLocked();
    }

    /** The card spoke a memory read-back ("memoryAck") to its end: its yes may now be taken.
     *  Null: it was cut off, muted or failed, and the read-back is dropped. */
    static void memorySpoken(String id) {
        MethodChannel channel = port;
        if (channel == null || !ready) return;
        HaleyAssistantSessionService.panelLog(id == null ? "memory read-back dropped" : "memory read-back spoken");
        try { channel.invokeMethod("memorySpoken", id); } catch (RuntimeException ignored) { }
    }

    /** Capture the existing sealed writer's observation without opening an engine or blocking speech. */
    static void beginNativeHistory(String words, String by, String turnId) {
        MethodChannel channel = port;
        if (channel == null || !ready || !unlockedNow()) return;
        try {
            channel.invokeMethod("unlocked", true);
            channel.invokeMethod("nativeHistoryBegin", Map.of("words", words, "by", by, "turnId", turnId));
        } catch (RuntimeException unavailable) { /* No queue or text fallback. */ }
    }

    /** Only the accepted local model result calls this, never the full Dart fallback. */
    static void completeNativeHistory(String words, String reply, String turnId) {
        MethodChannel channel = port;
        if (channel == null || !ready || !unlockedNow()) return;
        try {
            channel.invokeMethod("nativeHistoryComplete", Map.of("words", words, "reply", reply, "turnId", turnId));
        } catch (RuntimeException unavailable) { /* No queue or text fallback. */ }
    }

    /** Her full answer path for a plain question (online when allowed, else on the phone); null when none came. */
    static void answer(String said, String by, String turnId, Consumer<String> done) {
        MethodChannel channel = port;
        if (channel == null || !ready) { done.accept(null); return; }
        final boolean[] answered = {false};
        Handler main = new Handler(Looper.getMainLooper());
        Runnable late = () -> { if (!answered[0]) { answered[0] = true; done.accept(null); } };
        main.postDelayed(late, 220_000); // a whole answer from the phone's model takes longer than a short one
        try { channel.invokeMethod("unlocked", unlockedNow()); } catch (RuntimeException ignored) { }
        channel.invokeMethod("answer", Map.of("words", said, "by", by, "turnId", turnId), new MethodChannel.Result() {
            @Override public void success(Object reply) { finish(reply instanceof String s && !s.isBlank() ? s : null); }
            @Override public void error(String code, String message, Object details) { finish(null); }
            @Override public void notImplemented() { finish(null); }
            private void finish(String text) {
                if (answered[0]) return;
                answered[0] = true;
                main.removeCallbacks(late);
                done.accept(text);
            }
        });
    }

    /** A private exact-card preview result; never announced or saved. */
    static void documentChart(String csv, Consumer<Map<?, ?>> done) {
        MethodChannel channel = port;
        if (channel == null || !ready || !unlockedNow()) { done.accept(null); return; }
        Handler main = new Handler(Looper.getMainLooper());
        final boolean[] finished = {false};
        final Consumer<Map<?, ?>> finish = result -> {
            if (finished[0]) return;
            finished[0] = true;
            done.accept(result);
        };
        // Any result after the private deadline is dropped, not announced.
        main.postDelayed(() -> finish.accept(null), 15_000);
        try {
            channel.invokeMethod("unlocked", true);
            channel.invokeMethod("documentChart", csv, new MethodChannel.Result() {
                @Override public void success(Object value) { finish.accept(value instanceof Map ? (Map<?, ?>) value : null); }
                @Override public void error(String code, String msg, Object details) { finish.accept(null); }
                @Override public void notImplemented() { finish.accept(null); }
            });
        } catch (RuntimeException unavailable) { finish.accept(null); }
    }

    /** How the owner asked: spoken, typed, or a button of the card. Words only name it, they allow nothing. */
    static final String VOICE = "ownerVoice", TYPED = "ownerTyped", TAP = "ownerTap";

    private record ConsultPreview(Consumer<String> words, Runnable started) {}
    private static final java.util.Map<Long, ConsultPreview> consultPreviews = new java.util.HashMap<>();
    private static long nextConsultPreview;

    static void turn(String said, String by, Consumer<Map<String, Object>> done) {
        turn(said, by, null, done);
    }

    static void turn(String said, String by, Consumer<String> preview, Consumer<Map<String, Object>> done) {
        turn(said, by, null, preview, done);
    }

    static void turn(String said, String by, String turnId, Consumer<String> preview, Consumer<Map<String, Object>> done) {
        MethodChannel channel = port;
        if (channel == null || !ready) { done.accept(null); return; }
        final boolean[] answered = {false};
        final long token = ++nextConsultPreview;
        currentTurn = token;
        final boolean[] consulted = {false};
        Handler main = new Handler(Looper.getMainLooper());
        final long begun = android.os.SystemClock.elapsedRealtime();
        // Numbers only, never the words: for the cold-start receipts.
        HaleyDiagnostics.line("tool turn " + token + " asked resident=" + LocalChat.chatResident
                + " warming=" + LocalChat.warming + " busy=" + LocalChat.modelBusy());
        final boolean[] held = {false};
        Runnable late = new Runnable() {
            @Override public void run() {
                if (answered[0]) return;
                // A cold first ask spends the limit loading the model to choose the route
                // (RedMagic, Dec 19: "why do owls hoot" from cold). Cut off there, its "not
                // handled" came back late and was dropped as "That took too long". While the card
                // is open and a model is loading or running for it, the turn is still on its way:
                // it is waited for, as long as a written answer may take (owner: an open card
                // doesn't time out).
                long waited = android.os.SystemClock.elapsedRealtime() - begun;
                if (modelStillComing(token) && waited < MODEL_HOLD_MS) {
                    if (!held[0]) HaleyAssistantSessionService.panelLog("turn past " + TURN_LIMIT_MS / 1000
                            + " s while the model " + (LocalChat.warming ? "loads" : "runs") + ": waiting for it");
                    held[0] = true;
                    main.postDelayed(this, 500);
                    return;
                }
                consultPreviews.remove(token);
                answered[0] = true;
                HaleyDiagnostics.line("tool turn " + token + " still working after ms=" + waited);
                done.accept(Map.of("handled", true, "spoken", STILL_WORKING, "working", true));
            }
        };
        main.postDelayed(late, TURN_LIMIT_MS);
        if (preview != null) consultPreviews.put(token, new ConsultPreview(preview, () -> {
            if (answered[0] || consulted[0]) return;
            consulted[0] = true;
            main.removeCallbacks(late);
            // Both 210-second writes plus cancellation settlement and the lookup.
            main.postDelayed(late, 450_000);
        }));
        // The lock state goes first, on the same channel (so in order): memory refuses while locked.
        try { channel.invokeMethod("unlocked", unlockedNow()); } catch (RuntimeException ignored) { }
        Map<String, Object> intake = new java.util.HashMap<>();
        intake.put("words", said);
        intake.put("by", by);
        if (turnId != null) intake.put("turnId", turnId);
        if (preview != null) intake.put("previewToken", token);
        channel.invokeMethod("turn", intake, new MethodChannel.Result() {
            @SuppressWarnings("unchecked")
            @Override public void success(Object reply) {
                consultPreviews.remove(token);
                Map<String, Object> map = reply instanceof Map ? (Map<String, Object>) reply : null;
                if (answered[0]) {
                    if (consulted[0] || map != null && Boolean.TRUE.equals(map.get("conversationReply"))) return;
                    // Past the limit: show the late answer, never route the words again.
                    Context app = appContext;
                    if (app == null) return;
                    boolean handled = map != null && Boolean.TRUE.equals(map.get("handled"));
                    // A late reply no longer has the original delivery callback. Never move
                    // private content or its approval data to the generic announcer.
                    if (handled && Boolean.TRUE.equals(map.get("privateRead"))) return;
                    HaleyDiagnostics.line("tool turn " + token + " late result handled=" + handled + " ms="
                            + (android.os.SystemClock.elapsedRealtime() - begun));
                    announce(app, handled ? map : Map.of("spoken", "That took too long, and nothing was done. Ask me again."));
                    return;
                }
                answered[0] = true;
                HaleyDiagnostics.line("tool turn " + token + " result handled=" + (map != null && Boolean.TRUE.equals(map.get("handled")))
                        + " held=" + held[0] + " ms=" + (android.os.SystemClock.elapsedRealtime() - begun));
                main.removeCallbacks(late);
                if (map != null && ("code".equals(map.get("kind")) || "studio".equals(map.get("kind"))
                        || "document".equals(map.get("kind"))) && appContext != null) announce(appContext, map);
                done.accept(map);
            }
            @Override public void error(String code, String message, Object details) { failed(); }
            @Override public void notImplemented() { failed(); }
            private void failed() {
                consultPreviews.remove(token);
                main.removeCallbacks(late);
                if (answered[0]) {
                    Context app = appContext;
                    if (app != null) announce(app, Map.of("spoken", "That did not finish. Ask me again."));
                    return;
                }
                answered[0] = true;
                done.accept(null);
            }
        });
    }
}
