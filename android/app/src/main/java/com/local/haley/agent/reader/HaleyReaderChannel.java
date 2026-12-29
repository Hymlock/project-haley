package com.local.haley.agent.reader;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.net.Uri;
import android.os.Build;
import android.os.SystemClock;

import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import com.local.haley.agent.HaleyScreenPageRead;

import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodChannel;

/**
 * haley/reader, for the app and the headless engine:
 *  - "handle"(said): what to say when [said] is about reading a book, else null;
 *  - "readText"({text, title}) and "readFile"({uri, name}): start reading;
 *  - "hold"(bool): Haley is talking or listening, so the book waits;
 *  - "status", "books", "forget"(needle).
 */
public final class HaleyReaderChannel {
    private HaleyReaderChannel() {}

    private static final HaleyReaderTextRequest TEXT = new HaleyReaderTextRequest();
    private static boolean watchingScreen;

    private static synchronized void watchScreen(Context app) {
        if (watchingScreen) return;
        BroadcastReceiver off = new BroadcastReceiver() {
            @Override public void onReceive(Context context, Intent intent) {
                if (Intent.ACTION_SCREEN_OFF.equals(intent.getAction())) {
                    TEXT.cancel(SystemClock.elapsedRealtime());
                    HaleyReader.get(app).screenOff();
                }
            }
        };
        IntentFilter filter = new IntentFilter(Intent.ACTION_SCREEN_OFF);
        if (Build.VERSION.SDK_INT >= 33) app.registerReceiver(off, filter, Context.RECEIVER_NOT_EXPORTED);
        else app.registerReceiver(off, filter);
        watchingScreen = true;
    }

    /** One pending owner selection across native controls, Flutter and both engines. */
    public static long beginSelectedRead(Context context) {
        Context app = context.getApplicationContext();
        if (!HaleyReader.unlocked(app)) return 0;
        watchScreen(app);
        return HaleyReader.get(app).beginSelectedRead();
    }

    static long issueSelectedRead() { return TEXT.begin(SystemClock.elapsedRealtime()); }
    static boolean hasSelectedRead() { return TEXT.pending(SystemClock.elapsedRealtime()); }
    static boolean cancelSelectedRead() { return TEXT.cancel(SystemClock.elapsedRealtime()); }
    static boolean claimSelectedRead(long ticket) { return TEXT.claim(ticket, SystemClock.elapsedRealtime()); }
    public static boolean isSelectedRead(long ticket) { return TEXT.active(ticket, SystemClock.elapsedRealtime()); }
    public static boolean bindSelectedRead(long ticket, java.util.function.BooleanSupplier sameSource) {
        return TEXT.bind(ticket, SystemClock.elapsedRealtime(), sameSource);
    }
    public static void releaseSelectedRead(long ticket) { TEXT.release(ticket); }

    public static void register(Context context, BinaryMessenger messenger) {
        final Context app = context.getApplicationContext();
        watchScreen(app);
        new MethodChannel(messenger, "haley/reader").setMethodCallHandler((call, result) -> {
            HaleyReader r = HaleyReader.get(app);
            try {
                if (!HaleyReader.unlocked(app)) {
                    switch (call.method) {
                        case "beginTextRead", "readScreenPage", "readText", "readFile":
                            TEXT.cancel(SystemClock.elapsedRealtime());
                            result.success(HaleyReader.LOCKED);
                            return;
                        case "status": result.success(Map.of("active", false)); return;
                        case "books": result.success(List.of()); return;
                        default: // Halting or holding the current session remains available.
                    }
                }
                switch (call.method) {
                    case "handle": {
                        Object said = call.arguments;
                        if (said instanceof String spoken) {
                            var command = HaleyReaderCommands.parse(spoken, r.active(), false);
                            if (command != null && (command.kind == HaleyReaderCommands.Kind.OPEN
                                    || command.kind == HaleyReaderCommands.Kind.CONTINUE)) {
                                TEXT.cancel(SystemClock.elapsedRealtime());
                            }
                        }
                        // Commands may search the owner's folder: off the main thread.
                        new Thread(() -> {
                            String reply = said instanceof String s ? r.handle(s) : null;
                            new android.os.Handler(android.os.Looper.getMainLooper()).post(() ->
                                    result.success(HaleyReader.unlocked(app) ? reply : HaleyReader.publicReply(said instanceof String s ? s : "", reply)));
                        }, "haley-reader-handle").start();
                        return;
                    }
                    case "beginTextRead":
                        result.success(beginSelectedRead(app));
                        return;
                    case "cancelTextRead":
                        result.success(cancelSelectedRead());
                        return;
                    case "releaseTextRead": {
                        Object token = call.arguments;
                        if (token instanceof Number n) releaseSelectedRead(n.longValue());
                        result.success(null);
                        return;
                    }
                    case "readScreenPage": {
                        Object token = call.arguments;
                        if (!(token instanceof Number ticket)
                                || !TEXT.active(ticket.longValue(), SystemClock.elapsedRealtime())) {
                            result.success(Map.of("status", "stopped"));
                            return;
                        }
                        HaleyScreenPageRead.collect(app,
                                () -> TEXT.active(ticket.longValue(), SystemClock.elapsedRealtime())
                                        && HaleyReader.unlocked(app),
                                page -> {
                                    if (!"ok".equals(page.status()) || page.words().isBlank()) {
                                        result.success(Map.of("status", page.words().isBlank() && "ok".equals(page.status())
                                                ? "unavailable" : page.status()));
                                        return;
                                    }
                                    String label = page.limited() ? "what I could read on the page from here"
                                            : "the readable text on the page from here";
                                    try {
                                        String reply = r.openSelectedText(ticket.longValue(), page.words(), label);
                                        result.success(HaleyReader.TEXT_ENDED.equals(reply)
                                                ? Map.of("status", "stopped") : Map.of("status", "started", "reply", reply));
                                    } catch (RuntimeException failed) {
                                        result.success(Map.of("status", "failed"));
                                    }
                                });
                        return;
                    }
                    case "readText": {
                        Number ticket = call.argument("request");
                        String text = call.argument("text");
                        String title = call.argument("title");
                        result.success(ticket == null ? HaleyReader.TEXT_ENDED : r.openSelectedText(ticket.longValue(), text, title));
                        return;
                    }
                    case "readFile": {
                        TEXT.cancel(SystemClock.elapsedRealtime());
                        String uri = call.argument("uri");
                        String name = call.argument("name");
                        result.success(uri == null || name == null ? null : r.openFile(Uri.parse(uri), name));
                        return;
                    }
                    case "hold":
                        r.hold(Boolean.TRUE.equals(call.arguments));
                        result.success(null);
                        return;
                    case "status": {
                        Map<String, Object> m = new HashMap<>();
                        m.put("state", r.state().name());
                        m.put("active", r.active());
                        m.put("title", r.title());
                        m.put("percent", r.percent());
                        m.put("speed", (double) r.speed());
                        result.success(HaleyReader.unlocked(app) ? m : Map.of("active", false));
                        return;
                    }
                    case "books": {
                        List<Map<String, Object>> out = new ArrayList<>();
                        for (HaleyBookmarks.Book b : HaleyBookmarks.all(app)) {
                            Map<String, Object> m = new HashMap<>();
                            m.put("title", b.title);
                            m.put("percent", b.percent());
                            m.put("at", b.at);
                            out.add(m);
                        }
                        result.success(HaleyReader.unlocked(app) ? out : List.of());
                        return;
                    }
                    case "forget":
                        result.success(call.arguments instanceof String s ? HaleyBookmarks.forget(app, s) : 0);
                        return;
                    default:
                        result.notImplemented();
                }
            } catch (RuntimeException e) {
                result.success(null);
            }
        });
    }
}
