package com.local.haley.agent;

import android.content.Context;
import android.os.Handler;
import android.os.Looper;

import java.util.HashMap;
import java.util.Map;

import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodChannel;

/** The one undo list (HaleyUndoLog) for a Flutter engine: "screen" or "card". See lib/services/haley_undo.dart. */
public final class HaleyUndoChannel {
    private HaleyUndoChannel() { }

    public static void register(Context context, BinaryMessenger messenger, String owner) {
        HaleyUndoLog log = HaleyUndoLog.ONE;
        log.forget(owner); // an engine started again knows nothing of the old one's
        MethodChannel channel = new MethodChannel(messenger, "haley/undo");
        Handler main = new Handler(Looper.getMainLooper());
        if (owner.equals("screen")) {
            if (watch != null) log.unwatch(watch);
            watch = () -> main.post(() -> channel.invokeMethod("button",
                    log.fresh(Long.MIN_VALUE) ? "Undo" : log.canRedo(Long.MIN_VALUE) ? "Redo" : null));
            log.watch(watch);
        }
        channel.setMethodCallHandler((call, result) -> {
            switch (call.method) {
                case "did" -> {
                    Object id = call.argument("id");
                    log.did(owner, call.argument("group"), call.argument("kind"), way(context, channel, main, id));
                    result.success(null);
                }
                case "cannot" -> { log.cannot(owner, call.argument("group"), String.valueOf((Object) call.argument("say"))); result.success(null); }
                case "moved" -> { log.moved(); result.success(null); }
                case "undo" -> {
                    if (locked(context)) { result.success(null); return; }
                    // Only for what was done as this one request, by this engine (a pick put right).
                    if (call.argument("only") instanceof String only && !log.newestIs(owner, only)) { result.success(null); return; }
                    log.ask(String.valueOf((Object) call.argument("words")), owner.equals("screen"), result::success);
                }
                default -> result.notImplemented();
            }
        });
    }

    private static boolean locked(Context context) {
        android.app.KeyguardManager k = context.getSystemService(android.app.KeyguardManager.class);
        return k == null || k.isKeyguardLocked() || k.isDeviceLocked();
    }

    private static HaleyUndoLog.Reverse way(Context context, MethodChannel channel, Handler main, Object id) {
        return told -> {
                // Asked again right here: the phone may have been locked since the owner spoke.
                if (locked(context)) { told.accept(HaleyUndoLog.told(HaleyUndoLog.FAILED, "Unlock your phone first.")); return; }
                // Slow is not failed: the owner hears it is open, and only the real answer settles it.
                Runnable late = () -> told.accept(HaleyUndoLog.told(HaleyUndoLog.UNKNOWN, ""));
                main.postDelayed(late, 12_000);
                channel.invokeMethod("reverse", id, new MethodChannel.Result() {
                    @Override public void success(Object r) {
                        main.removeCallbacks(late);
                        Map<String, Object> out = new HashMap<>();
                        if (r instanceof Map<?, ?> m) for (Map.Entry<?, ?> e : m.entrySet()) out.put(String.valueOf(e.getKey()), e.getValue());
                        if (out.get("redo") instanceof Number again) out.put("redo", way(context, channel, main, again));
                        told.accept(out.isEmpty() ? null : out);
                    }
                    @Override public void error(String code, String message, Object details) { main.removeCallbacks(late); told.accept(HaleyUndoLog.told(HaleyUndoLog.FAILED, "I could not put that back.")); }
                    @Override public void notImplemented() { main.removeCallbacks(late); told.accept(null); }
                });
        };
    }

    /** Haley's own screen shows the same Undo button as the dock. */
    private static Runnable watch;

    public static void forget(String owner) {
        if (owner.equals("screen") && watch != null) { HaleyUndoLog.ONE.unwatch(watch); watch = null; }
        HaleyUndoLog.ONE.forget(owner);
    }
}
