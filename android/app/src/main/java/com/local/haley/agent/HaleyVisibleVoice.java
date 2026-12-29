package com.local.haley.agent;

import android.Manifest;
import android.app.Activity;
import android.app.KeyguardManager;
import android.content.Context;
import android.content.pm.PackageManager;
import android.os.PowerManager;
import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.EventChannel;
import io.flutter.plugin.common.MethodChannel;
import java.util.HashMap;
import java.util.Map;
import java.util.function.Consumer;

/** The visible foreground lane only. The stock build may omit packaged speech. */
public final class HaleyVisibleVoice implements AutoCloseable {
    public interface Callbacks {
        void event(String kind, String value);
        void stopped(String reason);
    }

    public interface Engine {
        default void visualize(boolean on) {}
        boolean start();
        boolean startPlaybackOnly(java.util.function.BooleanSupplier allowed);
        void stop();
        /** The utterance id its single end event carries ('spoken', 'speechCancelled', 'speechFailed' or 'speechMuted'), or null. */
        String speak(String reply);
        /** Starts a reply that is still being written: more() adds to it, and its end event comes after the last of it. */
        default String speakOpen(String first) { return speak(first); }
        /** More of the reply [id]; ignored once that reply is over. [last]: nothing comes after it. */
        default void more(String id, String words, boolean last) { }
        boolean cancelSpeech();
        void keepAlive();
        /** Off while a request is worked on: only the wake phrase opens hearing again. */
        default void hearing(boolean on) {}
        /** Words heard now were said without her name: they are never written to the log. */
        default void unnamed(boolean on) { }
        /** Listening stays open at least this long, however quiet it is. */
        default void waitFor(long ms) { }
    }

    public interface WakeTrial {
        boolean available();
        String activeLabel();
        String run(String label, Consumer<String> ready);
        void cancel();
    }

    private static WakeTrial wakeTrial(Context context) throws ReflectiveOperationException {
        return Class.forName("com.local.haley.agent.PackagedWakeTrial")
                .asSubclass(WakeTrial.class).getConstructor(Context.class)
                .newInstance(context.getApplicationContext());
    }

    private final Activity activity;
    private Engine current;
    private WakeTrial testingWake;
    private EventChannel channel;
    private EventChannel.EventSink events;
    private MethodChannel methods;
    private volatile boolean resumed;
    private boolean jarvisReady, jarvisActive;
    private Engine preview;
    private MethodChannel.Result previewResult;
    private MethodChannel jarvis;
    private String launchKey;

    public void receiveLaunch(android.content.Intent intent) {
        if (jarvisActive) stop();
        launchKey = intent == null ? null : intent.getStringExtra(WakeConversationPermit.EXTRA);
        if (intent != null) intent.removeExtra(WakeConversationPermit.EXTRA);
        offerWake();
        expectWords();
    }

    /** Her screen's side is attached, with or without a voice on this phone. */
    private boolean screenReady;
    private final Runnable handWords = this::handWords;
    private final android.os.Handler main = new android.os.Handler(android.os.Looper.getMainLooper());

    /**
     * A request the wake card opened this screen for. The conversation takes it when it starts; when
     * the microphone cannot start (muted, in use, no permission, a dialog in front) it is handed over
     * as words, so a page that was asked for opens either way.
     */
    private void handWords() {
        KeyguardManager keyguard = activity.getSystemService(KeyguardManager.class);
        if (!screenReady || !resumed || jarvisActive || keyguard == null || keyguard.isKeyguardLocked()) return;
        String said = HaleyWakeHandoff.takeText();
        if (said == null) return;
        WakeConversationPermit.INSTANCE.clear();
        launchKey = null;
        if (consumeFalseWake(said)) return;
        HaleyDiagnostics.line("screen took the card's request without voice");
        jarvis.invokeMethod("words", said);
    }

    /** This is control for a live voice turn, never text to deliver to the app. */
    private boolean consumeFalseWake(String words) {
        if (!HaleyWakeLearning.isFalseWake(words)) return false;
        HaleyWakeLearning.said(activity, wakeAttempt, words);
        if (current != null) {
            falseWakeClosing = true;
            current.cancelSpeech();
            stop();
        }
        return true;
    }

    private boolean falseWakeClosing;

    private void expectWords() {
        // Not the window's own view: this first runs before the screen is made.
        main.removeCallbacks(handWords);
        main.postDelayed(handWords, 1500);
    }

    private boolean validWake() {
        return mayStart() && HaleyBackgroundWakeService.allowed(activity,false)
                && WakeConversationPermit.INSTANCE.valid(launchKey,android.os.SystemClock.elapsedRealtime());
    }

    /**
     * The chat model starts loading the moment a conversation opens, while the owner is still
     * speaking. Loading it on the first question instead took 14 seconds (seen Dec 6), long enough
     * that the first request after opening Haley was lost.
     */
    private void warmChat() {
        final Context app = activity.getApplicationContext();
        Thread t = new Thread(() -> new LocalChat().warm(app), "haley-chat-warm");
        t.setDaemon(true);
        t.start();
    }

    private void offerWake() {
        if (jarvisReady && !jarvisActive && validWake()) jarvis.invokeMethod("wake",null);
    }
    private long generation;
    /** The wake that opened the conversation on this screen (wake learning's attempt); 0: none. */
    private volatile long wakeAttempt;

    private static volatile HaleyVisibleVoice shown;
    public HaleyVisibleVoice(Activity activity) { this.activity = activity; shown = this; }

    /** Background wake heard the phrase while Haley is on screen: start her conversation here. */
    static boolean wakeInApp() {
        HaleyVisibleVoice v = shown;
        if (v == null || !v.resumed || !v.jarvisReady || v.jarvisActive || v.current != null) return false;
        long now = android.os.SystemClock.elapsedRealtime();
        v.launchKey = WakeConversationPermit.INSTANCE.forward(WakeConversationPermit.INSTANCE.issue(now), now);
        v.offerWake();
        return v.launchKey != null;
    }

    private static Class<? extends Engine> packaged() throws ClassNotFoundException {
        return Class.forName("com.local.haley.agent.PackagedVoiceSession")
                .asSubclass(Engine.class);
    }

    /**
     * On a slow phone speech recognition and Haley's tools are made ready when wake listening
     * starts, so "Haley" is answered at once. Other phones are left as they are.
     */
    static void warmListener(Context c) {
        try {
            boolean slow = Boolean.TRUE.equals(packaged().getMethod("warmListener", Context.class).invoke(null, c));
            if (slow && HaleyBackgroundWakeService.backgroundTools(c)) HaleyHeadless.startAhead(c);
        } catch (ReflectiveOperationException | RuntimeException | LinkageError notInThisBuild) { }
    }

    private boolean mayStart() {
        return resumed && activity.hasWindowFocus() && mayContinue();
    }

    private boolean mayContinue() {
        KeyguardManager keyguard = activity.getSystemService(KeyguardManager.class);
        PowerManager power = activity.getSystemService(PowerManager.class);
        return resumed && !activity.isFinishing() &&
                activity.checkSelfPermission(Manifest.permission.RECORD_AUDIO)
                        == PackageManager.PERMISSION_GRANTED &&
                keyguard != null && !keyguard.isKeyguardLocked() &&
                !keyguard.isDeviceLocked() && power != null && power.isInteractive();
    }

    public void register(BinaryMessenger messenger) {
        jarvis = new MethodChannel(messenger,"com.local.haley/jarvis_wake");
        jarvis.setMethodCallHandler((call,result)->{
            switch (call.method) {
                case "ready":
                    try { packaged(); jarvisReady=true; }
                    catch (ClassNotFoundException | LinkageError missing) { jarvisReady=false; }
                    screenReady=true;
                    result.success(jarvisReady); offerWake(); expectWords(); return;
                case "start":
                    if(!validWake() || current!=null || testingWake!=null || events!=null ||
                            !WakeConversationPermit.INSTANCE.consume(launchKey,android.os.SystemClock.elapsedRealtime())){
                        result.success(false); return;
                    }
                    launchKey=null;
                    jarvisActive=true;
                    if (!start()) jarvisActive=false;
                    else {
                        warmChat();
                        // Wake learning: this conversation owns the wake that opened it (0 when none did).
                        wakeAttempt = HaleyWakeLearning.claimPanel();
                    }
                    result.success(jarvisActive); return;
                case "startManual":
                    // Explicit foreground HUD tap, not a background wake or an automatic restart.
                    if (!jarvisReady || !mayStart() || current != null || testingWake != null
                            || events != null) {
                        result.success(false);
                        return;
                    }
                    launchKey = null;
                    jarvisActive = true;
                    if (!start()) jarvisActive = false;
                    else warmChat();
                    result.success(jarvisActive);
                    return;
                default: result.notImplemented();
            }
        });
        receiveLaunch(activity.getIntent());
        channel = new EventChannel(messenger, "com.local.haley/local_voice_events");
        channel.setStreamHandler(new EventChannel.StreamHandler() {
            @Override public void onListen(Object ignored, EventChannel.EventSink sink) {
                if(jarvisActive)stop();
                events = sink;
            }
            @Override public void onCancel(Object ignored) {
                stop();
                events = null;
            }
        });
        methods = new MethodChannel(messenger, "com.local.haley/local_voice");
        methods.setMethodCallHandler((call, result) -> {
            if (HaleyVoiceSettings.handle(activity, call, result)) return;
            switch (call.method) {
                case "backgroundWakeStatus":
                    Map<String, Object> background = new HashMap<>();
                    background.put("running", HaleyBackgroundWakeService.busy());
                    background.put("status", HaleyBackgroundWakeService.status(activity));
                    background.put("detector", HaleyBackgroundWakeService.detectorSource());
                    background.put("paused", HaleyBackgroundWakeService.ownerWantsOn(activity) && HaleyBackgroundWakeService.paused(activity));
                    result.success(background);
                    return;
                case "startDictation":
                    // Her own listening closes first: the card's needs the microphone.
                    stop();
                    main.postDelayed(() -> result.success(HaleyAssistantService.showDictationSession(activity)), 400);
                    return;
                case "resumeBackgroundWake":
                    final boolean resumed = HaleyBackgroundWakeService.running()
                            ? HaleyBackgroundWakeService.resume(activity)
                            : mayStart() && current == null && testingWake == null
                                && HaleyBackgroundWakeService.requestStart(activity);
                    result.success(resumed);
                    return;
                case "startBackgroundWake":
                    result.success(mayStart() && current == null && testingWake == null &&
                            HaleyBackgroundWakeService.requestStart(activity));
                    return;
                case "stopBackgroundWake":
                    if (jarvisActive) stop();
                    HaleyBackgroundWakeService.requestStop(activity);
                    result.success(true);
                    return;
                case "wakeStatus":
                    wakeStatus(result);
                    return;
                case "tryWakePhrase": {
                    // {label, eraseConfirmed}: eraseConfirmed only after the owner confirmed the warning.
                    String candidate = null;
                    boolean eraseConfirmed = false;
                    if (call.arguments instanceof Map<?, ?> args && args.get("label") instanceof String label) {
                        candidate = label;
                        eraseConfirmed = Boolean.TRUE.equals(args.get("eraseConfirmed"));
                    }
                    if (!mayStart() || HaleyBackgroundWakeService.busy() || current != null || testingWake != null || events == null ||
                            candidate == null || candidate.length() > 100) {
                        result.success("not_ready");
                        return;
                    }
                    tryWakePhrase(candidate, eraseConfirmed, result);
                    return;
                }
                case "cancelWakePhrase":
                    if (testingWake != null) testingWake.cancel();
                    result.success(null);
                    return;
                // The owner's 3 to 5 takes of a custom wake word (#1007 item 6): memory only.
                case "wakeTakes":
                    result.success(HaleyWakeTakes.slots());
                    return;
                case "wakeTakeRecord": {
                    if (!(call.arguments instanceof Integer slot)) { result.success("failed"); return; }
                    if (!mayStart()) { result.success("not allowed"); return; }
                    if (current != null || testingWake != null) { result.success("mic busy"); return; }
                    new Thread(() -> {
                        String done = HaleyWakeTakes.record(activity, slot);
                        activity.runOnUiThread(() -> result.success(done));
                    }, "haley-wake-take").start();
                    return;
                }
                case "wakeTakesSave":
                    new Thread(() -> {
                        String done = HaleyWakeTakes.save(activity);
                        activity.runOnUiThread(() -> result.success(done));
                    }, "haley-wake-take").start();
                    return;
                case "wakeTakesClear":
                    HaleyWakeTakes.clear();
                    result.success(null);
                    return;
                case "onlineAllowed":
                    result.success(activity.checkSelfPermission(android.Manifest.permission.INTERNET)
                            == android.content.pm.PackageManager.PERMISSION_GRANTED);
                    return;
                case "available":
                    try { packaged(); result.success(true); }
                    catch (ClassNotFoundException | LinkageError ignored) { result.success(false); }
                    return;
                case "start":
                    if (!mayStart() || events == null || current != null || testingWake != null) {
                        result.success(false);
                        return;
                    }
                    result.success(start());
                    return;
                case "stop":
                    stop();
                    result.success(true);
                    return;
                case "takeTapped":
                    result.success(HaleyHeadless.takeTapped());
                    return;
                case "diag":
                    // One line for Haley's own diagnostics file (what the speech filter changed).
                    if (call.arguments instanceof String note && note.length() <= 300) {
                        HaleyDiagnostics.init(activity.getApplicationContext());
                        HaleyDiagnostics.line(note);
                    }
                    result.success(null);
                    return;
                case "keepAlive":
                    if (current != null && mayContinue()) current.keepAlive();
                    result.success(null);
                    return;
                case "speakOutputOnly":
                    // A map {text, setup: true} is first-run setup: it keeps talking while the owner
                    // is on the Android page Haley opened (owner, Dec 8), unlocked phone only.
                    Object arg = call.arguments;
                    boolean setup = arg instanceof java.util.Map<?, ?> m && Boolean.TRUE.equals(m.get("setup"));
                    if (arg instanceof java.util.Map<?, ?> m2) arg = m2.get("text");
                    if (!(arg instanceof String text) || text.isBlank() || text.length() > LONGEST) {
                        result.success(false);
                    } else {
                        playOutputOnly(text, result, setup, call.arguments instanceof java.util.Map<?, ?> o && Boolean.TRUE.equals(o.get("open")));
                    }
                    return;
                // More of the reply being said, while it is still being written.
                case "speakMore": {
                    Object words = call.argument("text"), utterance = call.argument("id");
                    boolean last = Boolean.TRUE.equals(call.argument("last"));
                    Engine talking = utterance == null ? preview : current;
                    String id = utterance == null ? previewSpeech : String.valueOf(utterance);
                    if (talking != null && id != null && words instanceof String more && more.length() <= LONGEST) talking.more(id, more, last);
                    result.success(null);
                    return;
                }
                case "cancelOutputOnly":
                    finishOutputOnly(false);
                    result.success(null);
                    return;
                case "cancelSpeech":
                    result.success(current != null && current.cancelSpeech());
                    return;
                case "speak":
                case "speakTracked":
                    Object asked = call.arguments instanceof java.util.Map<?, ?> o ? o.get("text") : call.arguments;
                    if (current == null || !mayContinue() || !(asked instanceof String text)
                            || text.isBlank() || text.length() > LONGEST) {
                        result.success(call.method.equals("speak") ? false : null);
                        return;
                    }
                    String id = call.arguments instanceof java.util.Map<?, ?> ? current.speakOpen(text) : current.speak(text);
                    // 'speak' keeps its boolean reply for older Dart; 'speakTracked' replies with the id.
                    if (call.method.equals("speak")) result.success(id != null);
                    else result.success(id);
                    return;
                default:
                    result.notImplemented();
            }
        });
    }

    private void wakeStatus(MethodChannel.Result result) {
        new Thread(() -> {
            Map<String, Object> state = new HashMap<>();
            state.put("available", false);
            state.put("label", "Haley");
            try {
                WakeTrial reader = wakeTrial(activity);
                if (reader.available()) {
                    state.put("available", true);
                    state.put("label", reader.activeLabel());
                }
            } catch (ReflectiveOperationException | RuntimeException | LinkageError ignored) {
                // The non-packaged app does not advertise an available trial.
            }
            activity.runOnUiThread(() -> result.success(state));
        }, "haley-wake-status").start();
    }

    private void tryWakePhrase(String candidate, boolean eraseConfirmed, MethodChannel.Result result) {
        final WakeTrial trial;
        try { trial = wakeTrial(activity); }
        catch (ReflectiveOperationException | RuntimeException | LinkageError unavailable) {
            result.success("unavailable");
            return;
        }
        testingWake = trial;
        if (!HaleyMicLease.acquire(trial)) {
            testingWake = null;
            result.success("not_ready");
            return;
        }
        new Thread(() -> {
            String outcome;
            // The one change transaction, in order on this thread: the screen warned and the owner
            // confirmed (eraseConfirmed), the change is recorded, the trial commits the preference,
            // then learning follows it. Leaving a custom word without the confirm changes nothing.
            if (!HaleyWakeLearning.beginChange(activity, candidate, eraseConfirmed)) {
                HaleyMicLease.release(trial);
                outcome = "confirm_needed";
            } else {
                try {
                    outcome = trial.run(candidate, state -> activity.runOnUiThread(() -> {
                        if (testingWake == trial && mayStart()) emit("wakeTrial", state);
                    }));
                } catch (RuntimeException | LinkageError failure) { outcome = "failed"; }
                finally { HaleyMicLease.release(trial); }
                if ("activated".equals(outcome)) HaleyWakeLearning.commitChange(activity, candidate);
                else HaleyWakeLearning.abortChange(activity);
            }
            final String completed = outcome;
            activity.runOnUiThread(() -> {
                if (testingWake == trial) testingWake = null;
                result.success(completed);
            });
        }, "haley-wake-trial").start();
    }

    private boolean allowOutputOnly() {
        KeyguardManager guard = activity.getSystemService(KeyguardManager.class);
        PowerManager screen = activity.getSystemService(PowerManager.class);
        return resumed && guard != null && !guard.isKeyguardLocked()
                && !guard.isDeviceLocked() && screen != null && screen.isInteractive();
    }

    private boolean unlockedScreen() {
        KeyguardManager guard = activity.getSystemService(KeyguardManager.class);
        PowerManager screen = activity.getSystemService(PowerManager.class);
        return guard != null && !guard.isKeyguardLocked() && !guard.isDeviceLocked() && screen != null && screen.isInteractive();
    }

    private void playOutputOnly(String text, MethodChannel.Result result) { playOutputOnly(text, result, false, false); }

    /** More than this is not one reply. */
    private static final int LONGEST = 20_000;
    /** The utterance the playback-only voice is saying. */
    private String previewSpeech;

    private boolean setupSpeech;

    private void playOutputOnly(String text, MethodChannel.Result result, boolean setup, boolean open) {
        // Saying a typed reply needs no microphone, so "Haley" listening in the background
        // is no reason to stay silent (it was: every typed answer went unsaid while wake was on).
        String refused = setup ? (!unlockedScreen() ? "locked" : current != null ? "voice-session" : null)
                : !allowOutputOnly() ? "locked-or-hidden" : !activity.hasWindowFocus() ? "no-focus"
                : current != null ? "voice-session" : testingWake != null ? "wake-test" : null;
        if (refused != null) {
            HaleyDiagnostics.line("voice typed-reply not said: " + refused);
            result.success(false);
            return;
        }
        finishOutputOnly(false);
        previewResult = result;
        try {
            preview = packaged().getConstructor(Context.class, Callbacks.class)
                    .newInstance(activity.getApplicationContext(), new Callbacks() {
                        @Override public void event(String kind, String value) {
                            if (previewResult != result) return;
                            switch (kind) {
                                case "spoken" -> finishOutputOnly(true);
                                case "speechMuted", "speechFailed", "speechCancelled" -> finishOutputOnly(false);
                            }
                        }
                        @Override public void stopped(String reason) {
                            if (previewResult == result) finishOutputOnly(false);
                        }
                    });
            setupSpeech = setup;
            screenOn(true);
            if (!preview.startPlaybackOnly(setup ? this::unlockedScreen : this::allowOutputOnly) 
                    || (previewSpeech = open ? preview.speakOpen(text) : preview.speak(text)) == null)
                finishOutputOnly(false);
        } catch (ReflectiveOperationException | RuntimeException | LinkageError e) {
            finishOutputOnly(false);
        }
    }

    private void finishOutputOnly(boolean completed) {
        MethodChannel.Result result = previewResult;
        Engine engine = preview;
        previewResult = null;
        preview = null;
        previewSpeech = null;
        if (engine != null) { engine.stop(); screenOn(false); }
        if (result != null) result.success(completed);
    }

    private void screenOn(boolean on) {
        if (on) activity.getWindow().addFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        else activity.getWindow().clearFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
    }

    public void setWindowFocused(boolean focused) {
        if (!focused && !setupSpeech) finishOutputOnly(false);
        if (focused) {
            offerWake();
            // The owner left "Haley" on: bring background wake back after Haley reopens.
            HaleyBackgroundWakeService.resumeIfOwnerWantsOn(activity);

            // Right after an update Android's assistant service is not ready on the first focus,
            // so the start was refused once and never tried again ("Haley" stayed off).
            android.os.Handler retry = new android.os.Handler(android.os.Looper.getMainLooper());
            for (long wait : new long[] {2000, 5000, 10000, 20000}) {
                retry.postDelayed(() -> {
                    if (activity.hasWindowFocus()) HaleyBackgroundWakeService.resumeIfOwnerWantsOn(activity);
                }, wait);
            }
        }
        if (!focused && jarvisActive) stop();
        if (!focused && testingWake != null) testingWake.cancel();
        // Losing focus ends the live utterance as cancelled, so it can never count as delivered.
        if (!focused && current != null) current.cancelSpeech();
    }

    private boolean start() {
        finishOutputOnly(false);
        final Object lease = new Object();
        // Background wake lets go of the microphone within a moment of Haley coming forward.
        boolean got = HaleyMicLease.acquire(lease);
        for (int i = 0; !got && i < 10 && HaleyBackgroundWakeService.busy(); i++) {
            android.os.SystemClock.sleep(60);
            got = HaleyMicLease.acquire(lease);
        }
        if (!got) return false;
        final long session = ++generation;
        falseWakeClosing = false;
        try {
            Engine engine = packaged().getConstructor(Context.class, Callbacks.class)
                    .newInstance(activity.getApplicationContext(), new Callbacks() {
                        @Override public void event(String kind, String value) {
                            if (session != generation || current == null || falseWakeClosing) return;
                            if (!mayContinue()) { stop(); return; }
                            // Wake learning: accepted transcripts pass here before routing (labels only).
                            if ("transcript".equals(kind)) {
                                if (consumeFalseWake(value)) return;
                                HaleyWakeLearning.said(activity, wakeAttempt, value);
                            }
                            if ("captureOpened".equals(kind)) HaleyWakeLearning.listening(wakeAttempt);
                            // The screen stays on while she speaks, however long that is.
                            if ("state".equals(kind) && value != null && value.startsWith("Speaking")) screenOn(true);
                            else if (("spoken".equals(kind) || kind.startsWith("speech")) && preview == null) screenOn(false);
                            emit(kind, value);
                        }
                        @Override public void stopped(String reason) {
                            HaleyMicLease.release(lease);
                            // Wake learning: the conversation a wake opened is over; its attempt ends with it.
                            // Ended on purpose after listening, or by a failure (which says nothing about the wake).
                            if (wakeAttempt != 0) {
                                HaleyWakeLearning.sessionEnded(activity, wakeAttempt, "Conversation ended.".equals(reason)
                                        ? HaleyWakeLearning.END_CONVERSATION : HaleyWakeLearning.END_TECHNICAL);
                                wakeAttempt = 0;
                            }
                            if (session != generation) return;
                            current = null;
                            screenOn(false);
                            emit("stopped", reason);
                            jarvisActive=false;
                            expectWords(); // a request that came meanwhile
                        }
                    });
            engine.visualize(true);
            current = engine;
            if (engine.start()) {
                // A request heard over another app that needed Haley's tools.
                // Taken only as it is delivered: a conversation that ends first leaves it for handWords.
                activity.getWindow().getDecorView().postDelayed(() -> {
                    if (session != generation || current == null || !mayContinue()) { expectWords(); return; }
                    if (falseWakeClosing) return;
                    String said = HaleyWakeHandoff.takeText();
                    if (said == null || consumeFalseWake(said)) return;
                    emit("capture", "clean");
                    emit("transcript", said);
                }, 400);
                return true;
            }
            current = null;
        } catch (ReflectiveOperationException | RuntimeException | LinkageError ignored) {
            current = null;
        }
        HaleyMicLease.release(lease);
        return false;
    }

    private void emit(String kind, String value) {
        if(jarvisActive) {
            jarvis.invokeMethod("event",java.util.Collections.singletonMap(kind,value));
            return;
        }
        EventChannel.EventSink sink = events;
        if (sink == null) return;
        Map<String, String> event = new HashMap<>();
        event.put("type", kind);
        event.put("value", value);
        sink.success(event);
    }

    public void setResumed(boolean visible) {
        resumed = visible;
        HaleyBackgroundWakeService.appVisible = visible;
        if (!visible) { launchKey=null; stop(); } else { offerWake(); expectWords(); }
    }

    private void stop() {
        finishOutputOnly(false);
        if (testingWake != null) testingWake.cancel();
        if (current == null) return;
        current.stop();
        // Do not allow a new recorder until native confirms the old one closed.
    }

    @Override public void close() {
        resumed = false;
        main.removeCallbacks(handWords);
        stop();
        if(jarvis!=null)jarvis.setMethodCallHandler(null);
        generation++;
        events = null;
        if (channel != null) channel.setStreamHandler(null);
        if (methods != null) methods.setMethodCallHandler(null);
    }
}
