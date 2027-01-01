package com.local.haley.agent;

import android.app.KeyguardManager;
import android.content.Context;
import android.content.ComponentCallbacks2;
import android.content.res.Configuration;
import android.os.Handler;
import android.os.Looper;
import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodChannel;
import java.io.IOException;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/** Text-only in-process bridge to Haley's existing llama.cpp JNI runtime. */
public final class EmbeddedHaleyChat implements AutoCloseable, ComponentCallbacks2 {
    /** The card, while a request of its own waits for the chat model to load: it shows that she is thinking. */
    static volatile Runnable onModelWait;
    private final Context app;
    private final Handler main = new Handler(Looper.getMainLooper());
    private final ExecutorService worker = Executors.newSingleThreadExecutor();
    private volatile LocalChat active;
    private MethodChannel.Result pending;
    private MethodChannel channel;
    private long plannerLease;
    private boolean listeningForMemoryPressure;
    private boolean activeIsPlanner;
    private boolean activeIsRephrase;

    public EmbeddedHaleyChat(Context context) { app = context.getApplicationContext(); }

    private static final java.util.Set<EmbeddedHaleyChat> LIVE =
        java.util.Collections.newSetFromMap(new java.util.concurrent.ConcurrentHashMap<>());

    /** The owner's stop, or a newer request: the model call still running for an older turn ends
     *  now, wherever it is (RedMagic, Dec 31: "stop" while the words were still being sorted left
     *  that call running five minutes at her own limit, the card already gone). */
    static void stopAll() {
        for (EmbeddedHaleyChat chat : LIVE) {
            LocalChat job = chat.active;
            if (job != null) job.stop();
        }
    }

    public void register(BinaryMessenger messenger) {
        LIVE.add(this);
        if (channel != null) channel.setMethodCallHandler(null);
        if (!listeningForMemoryPressure) {
            app.registerComponentCallbacks(this);
            listeningForMemoryPressure = true;
        }
        channel = new MethodChannel(messenger, "com.local.haley/embedded_chat");
        channel.setMethodCallHandler((call, result) -> {
            if ("beginPlanner".equals(call.method)) {
                if (!unlocked()) { result.error("LOCKED", "Unlock the device first.", null); return; }
                yieldRephrase();
                if (active != null) { result.error("BUSY", "Haley is still answering.", null); return; }
                releasePlanner();
                plannerLease = LocalChat.JOBS.incrementAndGet();
                result.success(plannerLease);
                return;
            }
            if ("endPlanner".equals(call.method)) {
                if (call.arguments instanceof Number lease && lease.longValue() == plannerLease) {
                    releasePlanner();
                }
                result.success(null);
                return;
            }
            if ("cancel".equals(call.method)) {
                LocalChat job = active;
                if (job != null) job.stop();
                releasePlanner();
                result.success(job != null);
                return;
            }
            if ("lastTiming".equals(call.method)) {
                // Durations of the last finished chat only; no prompt or reply text.
                LocalChat.Timing t = LocalChat.lastTiming;
                if (t == null) { result.success(null); return; }
                java.util.Map<String, Object> out = new java.util.HashMap<>();
                out.put("provisionMs", (int) Math.min(Integer.MAX_VALUE, t.provisionMs));
                out.put("nativeMs", (int) Math.min(Integer.MAX_VALUE, t.nativeMs));
                out.put("promptChars", t.promptChars);
                out.put("replyChars", t.replyChars);
                result.success(out);
                return;
            }
            if ("cutOff".equals(call.method)) { result.success(LocalChat.takeCutOff(app)); return; }
            // Whether the chat model is in memory now (no load needed to ask it something small).
            if ("resident".equals(call.method)) { result.success(LocalChat.chatResident); return; }
            // In memory now, or loaded for this: waits for a load already going, or does one through
            // the same slot. Only with one of Haley's screens in front; false when it could not.
            if ("warmed".equals(call.method)) {
                if (HaleyFit.onlineOnly(app)) { result.success(false); return; }
                Runnable told = onModelWait;
                if (told != null && !LocalChat.chatResident) told.run();
                Thread wait = new Thread(() -> {
                    long until = android.os.SystemClock.elapsedRealtime() + 18_000;
                    int refused = 0, taken = 0;
                    while (!LocalChat.chatResident && android.os.SystemClock.elapsedRealtime() < until) {
                        // The see-through screen may be a moment behind the question; after two
                        // seconds of refusals it will not load, and nobody is kept waiting for it.
                        // A picture or song keeps the chip for minutes: five seconds tells.
                        if (LocalChat.modelBusy() && !LocalChat.warming) { if (++taken > 50) break; } else taken = 0;
                        if (LocalChat.warming || LocalChat.modelBusy()) refused = 0;
                        else if (!new LocalChat().warm(app) && ++refused > 20) break;
                        if (!LocalChat.chatResident) android.os.SystemClock.sleep(100);
                    }
                    main.post(() -> result.success(LocalChat.chatResident));
                }, "haley-router-model");
                wait.setDaemon(true);
                wait.start();
                return;
            }
            if ("busy".equals(call.method)) {
                result.success(LocalChat.modelBusy() && !LocalChat.warming && !LocalChat.chatResident);
                return;
            }
            if ("warming".equals(call.method)) {
                result.success(LocalChat.warming);
                return;
            }
            if ("cancelRephrase".equals(call.method)) {
                LocalChat job = active;
                if (job != null && activeIsRephrase) job.stop();
                result.success(null);
                return;
            }
            if ("rephrase".equals(call.method)) {
                // Haley's spoken-line cache: only with the chat model already loaded and nothing
                // else running. Never loads a model and never touches a planner. null = not now.
                if (!LocalChat.chatResident || active != null || plannerLease != 0 || !unlocked()) {
                    result.success(null);
                    return;
                }
                final String prompt;
                try {
                    prompt = makePrompt(call.arguments, ChatModel.format(app, ChatModel.Role.CHAT));
                } catch (IllegalArgumentException e) {
                    result.success(null);
                    return;
                }
                final LocalChat job = new LocalChat();
                active = job;
                activeIsPlanner = false;
                activeIsRephrase = true;
                pending = result;
                worker.execute(() -> {
                    String reply = null;
                    try {
                        reply = job.rephrase(app, prompt);
                    } catch (Exception | LinkageError ignored) { }
                    final String out = reply;
                    main.post(() -> complete(job, out, null));
                });
                return;
            }
            final boolean planner = "plan".equals(call.method);
            // "chatFull": a conversation answer, as long as it needs to be. Its first sentences go back
            // as "piece" calls while the rest is still being written.
            final boolean full = "chatFull".equals(call.method);
            if (!planner && !full && !"chat".equals(call.method)) { result.notImplemented(); return; }
            if (!unlocked()) { result.error("LOCKED", "Unlock the device first.", null); return; }
            yieldRephrase();
            if (active != null) { result.error("BUSY", "Haley is still answering.", null); return; }
            final String prompt;
            final PlannerInput plan;
            final List<String[]> turns;
            final List<String[]> fallbackTurns;
            final ChatModel.Format format;
            try {
                format = ChatModel.format(app, planner ? ChatModel.Role.AGENT : ChatModel.Role.CHAT);
                plan = planner ? makePlannerInput(call.arguments, format) : null;
                if (plan != null && (plannerLease <= 0 || plan.lease() != plannerLease)) {
                    result.error("PLANNER_EXPIRED", "The offline task stopped. Start it again.", null);
                    return;
                }
                turns = plan == null ? makeTurns(call.arguments) : null;
                fallbackTurns = plan == null ? fallbackTurns(call.arguments, turns) : null;
                prompt = plan == null ? ChatModel.render(format, turns) : plan.full();
            } catch (IllegalArgumentException e) {
                // The reason is for the log; the owner hears plain words (Dec 30: the raw check
                // text reached the owner as her answer).
                HaleyDiagnostics.line("chat refused (" + e.getMessage() + ")");
                result.error("INVALID_CHAT", "I could not put that question together for the offline model. Ask it again in fewer words.", null);
                return;
            }
            final LocalChat job = new LocalChat();
            if (!planner) releasePlanner();
            active = job;
            activeIsPlanner = planner;
            activeIsRephrase = false;
            pending = result;
            worker.execute(() -> {
                try {
                    long[] stats = plan != null && plan.measured() ? new long[10] : null;
                    String reply = full ? job.answerInFull(app, turns, fallbackTurns, words -> {
                        main.post(() -> { if (active == job && channel != null && unlocked()) channel.invokeMethod("piece", words); });
                        return active == job;
                    }) : plan == null ? job.answerTurns(app, format, turns, fallbackTurns)
                        : job.answerConversation(app, prompt, plan.compact(), stats, plan.lease(), plan.threads());
                    Object response = plan == null ? reply
                        : Map.of("reply", reply, "timing", plannerTiming(stats));
                    main.post(() -> complete(job, response, null));
                } catch (LocalChat.PlannerBudgetException e) {
                    main.post(() -> complete(job, null,
                        "That offline goal has too much context. Narrow it to one file or a smaller step."));
                } catch (LocalChat.NoChatException e) {
                    // Never suggest going online while privacy mode is on or Online is off.
                    String why = HaleyFit.NO_CHAT.equals(e.getMessage()) ? HaleyFit.noChatHere(app) : e.getMessage();
                    main.post(() -> complete(job, null, why));
                } catch (IOException | LinkageError e) {
                    main.post(() -> complete(job, null,
                        "Haley could not load or run the bundled offline model."));
                } catch (Exception e) {
                    main.post(() -> complete(job, null, "Haley's offline model did not finish."));
                }
            });
        });
    }

    /** Real work comes first: a running rewording for the cache is stopped and answers null.
     *  The single worker runs the next job after it, so the two never overlap. */
    private void yieldRephrase() {
        LocalChat job = active;
        if (job == null || !activeIsRephrase) return;
        job.stop();
        MethodChannel.Result callback = pending;
        active = null;
        activeIsRephrase = false;
        pending = null;
        if (callback != null) callback.success(null);
    }

    private boolean unlocked() {
        KeyguardManager keyguard = app.getSystemService(KeyguardManager.class);
        return keyguard != null && !keyguard.isDeviceLocked();
    }

    private void complete(LocalChat job, Object response, String error) {
        if (active != job || pending == null) return;
        MethodChannel.Result callback = pending;
        active = null;
        activeIsPlanner = false;
        activeIsRephrase = false;
        pending = null;
        if (!unlocked()) callback.error("LOCKED", "Unlock the device first.", null);
        else if (error != null) callback.error(HaleyFit.onlineOnly(app) ? "NO_CHAT" : "OFFLINE_CHAT", error, null);
        else callback.success(response);
    }

    record PlannerInput(String full, String compact, boolean measured, long lease, int threads) {}

    static PlannerInput makePlannerInput(Object argument) {
        return makePlannerInput(argument, ChatModel.Format.CHATML);
    }

    static PlannerInput makePlannerInput(Object argument, ChatModel.Format format) {
        if (!(argument instanceof Map<?, ?> item)
            || !(item.get("full") instanceof List<?> full) || full.size() != 2
            || !(item.get("compact") instanceof List<?> compact) || compact.size() != 2
            || !(full.get(0) instanceof Map<?, ?> system) || !"system".equals(system.get("role"))
            || !system.equals(compact.get(0))
            || !(item.get("timing") instanceof Boolean measured)
            || !(item.get("lease") instanceof Number lease) || lease.longValue() <= 0)
            throw new IllegalArgumentException("Invalid offline planner request.");
        final Object configured = item.get("threads");
        if (!(configured instanceof Integer threads) ||
            (threads != 0 && threads != 4 && threads != 6 && threads != 8))
            throw new IllegalArgumentException("Unsupported planner thread count.");
        return new PlannerInput(makePrompt(full, format), makePrompt(compact, format), measured, lease.longValue(), threads);
    }

    static Map<String, Long> plannerTiming(long[] stats) {
        if (stats == null || stats.length != 10 || stats[0] != 1) return Map.of();
        String[] labels = {"loadUs", "contextUs", "tokenizeUs", "prefillUs",
            "decodeUs", "totalUs", "inputTokens", "outputTokens", "threads"};
        Map<String, Long> timing = new java.util.LinkedHashMap<>();
        for (int i = 0; i < labels.length; ++i) {
            if (stats[i + 1] >= 0) timing.put(labels[i], stats[i + 1]);
        }
        return timing;
    }

    static String makePrompt(Object argument) {
        return makePrompt(argument, ChatModel.Format.CHATML);
    }

    static String makePrompt(Object argument, ChatModel.Format format) {
        return ChatModel.render(format, makeTurns(argument));
    }

    /** Most turns and characters one prompt takes; older turns are dropped first. */
    static final int MOST_TURNS = 9, MOST_CHARS = 7000;

    /**
     * The conversation as turns, trimmed to what one prompt takes: the system turn and the
     * question are always kept, and the oldest turns in between go first (Dec 30: a long chat sent
     * 24 earlier turns and the owner was shown "Provide up to nine bounded chat messages."). Only
     * a malformed call, which no path of hers makes, is refused.
     */
    static List<String[]> makeTurns(Object argument) {
        if (!(argument instanceof List<?> messages) || messages.isEmpty())
            throw new IllegalArgumentException("Provide up to nine bounded chat messages.");
        List<String[]> all = new java.util.ArrayList<>();
        for (int i = 0; i < messages.size(); i++) {
            if (!(messages.get(i) instanceof Map<?, ?> item) ||
                !(item.get("role") instanceof String role) ||
                !(item.get("content") instanceof String text) || text.trim().isEmpty() ||
                !(role.equals("user") || role.equals("assistant") || (i == 0 && role.equals("system"))))
                throw new IllegalArgumentException("Invalid, oversized, or unsupported chat message.");
            all.add(new String[] {role, text});
        }
        if (!all.get(all.size() - 1)[0].equals("user")) throw new IllegalArgumentException("A user question must end the conversation.");
        String[] system = all.get(0)[0].equals("system") ? all.remove(0) : null;
        String[] question = all.remove(all.size() - 1);
        int room = MOST_CHARS - question[1].length() - (system == null ? 0 : system[1].length());
        if (room < 0) {
            // The question and her instructions alone are too long: shorten the instructions,
            // never the owner's words.
            if (system == null || question[1].length() > MOST_CHARS - 200)
                throw new IllegalArgumentException("Invalid, oversized, or unsupported chat message.");
            system = new String[] {"system", system[1].substring(0, MOST_CHARS - question[1].length())};
            room = 0;
        }
        int slots = MOST_TURNS - 1 - (system == null ? 0 : 1);
        java.util.LinkedList<String[]> kept = new java.util.LinkedList<>();
        for (int i = all.size() - 1; i >= 0 && kept.size() < slots; i--) {
            if (all.get(i)[1].length() > room) break;
            room -= all.get(i)[1].length();
            kept.addFirst(all.get(i));
        }
        // A kept history must not start with her reply to a question that was dropped.
        while (!kept.isEmpty() && kept.getFirst()[0].equals("assistant")) kept.removeFirst();
        List<String[]> turns = new java.util.ArrayList<>();
        if (system != null) turns.add(new String[] {"system", ChatModel.escape(system[1])});
        for (String[] t : kept) turns.add(new String[] {t[0], ChatModel.escape(t[1])});
        turns.add(new String[] {"user", ChatModel.escape(question[1])});
        return turns;
    }

    /** Only the bridge's explicit owner text may replace the memory-prefixed turn. */
    private static List<String[]> fallbackTurns(Object argument, List<String[]> turns) {
        final List<?> messages = (List<?>) argument;
        final Map<?, ?> last = (Map<?, ?>) messages.get(messages.size() - 1);
        if (!(last.get("ownerText") instanceof String owner) || owner.isBlank()
                || !(last.get("content") instanceof String content)
                || !content.endsWith("\n\nTHE OWNER SAYS: " + owner)) return turns;
        final List<String[]> out = new java.util.ArrayList<>(turns);
        out.set(out.size() - 1, new String[]{"user", ChatModel.escape(owner)});
        return out;
    }

    private void releasePlanner() {
        final long lease = plannerLease;
        if (lease == 0) return;
        plannerLease = 0;
        if (active != null && activeIsPlanner) active.stop();
        worker.execute(() -> LocalChat.releasePlanner(lease));
    }

    @Override public void onConfigurationChanged(Configuration configuration) {}
    @Override public void onLowMemory() { main.post(() -> { if (!worker.isShutdown()) releasePlanner(); }); }
    @Override public void onTrimMemory(int level) {
        // On a phone that can take it, the kept model stays through "running low" notes while Haley is
        // in front; it still goes at TRIM_MEMORY_COMPLETE and when her screen leaves (HaleyMemoryRoom).
        if (level >= ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW
                && (level >= ComponentCallbacks2.TRIM_MEMORY_COMPLETE || !HaleyMemoryRoom.holdsInFront(app))) onLowMemory();
        // Out of sight, the kept chat model (about 3 GB) is what Android kills Haley for (phone,
        // Dec 8: ten restarts at 4 to 5 GB). Keep it 5 minutes once Haley's screen is hidden, not 30; later renewals off screen keep that.
        if (level >= ComponentCallbacks2.TRIM_MEMORY_UI_HIDDEN) LocalChat.keepChatModelBriefly();
    }

    @Override public void close() {
        if (listeningForMemoryPressure) app.unregisterComponentCallbacks(this);
        listeningForMemoryPressure = false;
        releasePlanner();
        if (channel != null) channel.setMethodCallHandler(null);
        channel = null;
        if (active != null) active.stop();
        if (pending != null) pending.error("CLOSED", "Haley's chat session closed.", null);
        active = null;
        pending = null;
        // Let the ownership-scoped native cleanup already queued above run.
        worker.shutdown();
    }
}
