package com.local.haley.agent;

import android.content.Context;
import android.content.SharedPreferences;

import java.util.Objects;

import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodChannel;

/**
 * haley/record: one change at a time to what her screen and the card keep together (haley_record.dart).
 * Both engines live in this process, so one lock settles who was first. A change made to something
 * that is no longer what is stored is refused, and the engine makes it again on the newer one.
 */
public final class HaleyRecord {
    private static final Object LOCK = new Object();
    static final String CHAT_BOUNDARY = "flutter.haley_live_chat_boundary_v1";

    public static void register(Context context, BinaryMessenger messenger) {
        final Context app = context.getApplicationContext();
        new MethodChannel(messenger, "haley/record").setMethodCallHandler((call, result) -> {
            String key = call.argument("key"), next = call.argument("new");
            // Her own records only, where the shared_preferences plugin keeps them.
            if (!call.method.equals("swap") || key == null || !key.startsWith("haley_") || next == null) { result.notImplemented(); return; }
            result.success(swap(app.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE), "flutter." + key, call.argument("old"), next));
        });
    }

    private static boolean swap(SharedPreferences store, String key, String old, String next) {
        synchronized (LOCK) {
            Object now = store.getAll().get(key);
            if (!Objects.equals(now, old)) return false;
            // In memory at once, for both; on disk right after.
            store.edit().putString(key, next).apply();
            return true;
        }
    }

    /** The native panel writes the same metadata as explicit New Chat on the app.
     * Never called for an automatic standby/lock/view handoff. */
    static void endLiveChat(Context context) {
        synchronized (LOCK) {
            try {
                final SharedPreferences store = context.getApplicationContext()
                        .getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE);
                final String next = HaleyWakeConversation.nextBoundary(store.getAll().get(CHAT_BOUNDARY),
                        System.currentTimeMillis() * 1000L);
                store.edit().putString(CHAT_BOUNDARY, next).apply();
            } catch (RuntimeException ignored) { /* The native caller still stops and drops its local history. */ }
        }
    }

    private HaleyRecord() {}
}
