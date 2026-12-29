package com.local.haley.agent;


import android.content.Context;
import android.os.Handler;
import android.os.Looper;

import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodChannel;

/**
 * Haley's own app settings that voice and the planner may change (haley/app_control):
 * which chat model to prefer, and pausing or resuming the background wake microphone.
 * Only fixed values are accepted. Choosing a model keeps the published-file and hash
 * checks (ChatModel); the current model is let go so the next answer loads the choice.
 * Pausing uses the same pause as the notification button and "stop listening".
 */
public final class HaleyAppControlBridge {
    private HaleyAppControlBridge() {}

    private static final ExecutorService WORKER = Executors.newSingleThreadExecutor();
    private static final Handler MAIN = new Handler(Looper.getMainLooper());

    public static void register(Context context, BinaryMessenger messenger) {
        register(context, messenger, false);
    }

    /** The wake card's engine: the same, and a model is never changed while the phone is locked. */
    public static void registerHomeModels(Context context, BinaryMessenger messenger) {
        register(context, messenger, true);
    }

    private static void register(Context context, BinaryMessenger messenger, boolean home) {
        final Context app = context.getApplicationContext();
        new MethodChannel(messenger, "haley/app_control").setMethodCallHandler((call, result) -> {
            switch (call.method) {
                case "models":
                    WORKER.execute(() -> { Map<String, Object> out = models(app); out.put("locked", home && locked(app)); MAIN.post(() -> result.success(out)); });
                    break;
                case "setModel": {
                    String id = call.argument("id");
                    WORKER.execute(() -> {
                        Object out = home && locked(app)
                            ? "LOCKED" : setModel(app, id);
                        MAIN.post(() -> result.success(out));
                    });
                    break;
                }
                case "wakeListening":
                    result.success(HaleyBackgroundWakeService.listeningPhase(app));
                    break;
                case "setVoicePace": {
                    String direction = call.argument("direction");
                    result.success(direction == null || locked(app) ? null : HaleyVoicePace.set(app, direction));
                    break;
                }
                case "mic": {
                    Boolean pause = call.argument("pause");
                    result.success(pause == null ? null : locked(app) ? "LOCKED" : mic(app, pause));
                    break;
                }
                default:
                    result.notImplemented();
            }
        });
    }

    static Map<String, Object> models(Context context) {
        List<Map<String, Object>> list = new ArrayList<>();
        for (ChatModel.Known k : ChatModel.KNOWN) {
            Map<String, Object> m = new HashMap<>();
            m.put("id", ChatModel.idOf(k));
            java.io.File f = ChatModel.fileOf(context, k);
            m.put("present", f != null && f.isFile() && f.length() == k.size());
            list.add(m);
        }
        ChatModel.Known now = ChatModel.present(context, ChatModel.Role.CHAT);
        Map<String, Object> out = new HashMap<>();
        out.put("models", list);
        out.put("preferred", ChatModel.preferred(context));
        out.put("chat", now == null ? "bundled" : ChatModel.idOf(now));
        out.put("residentChat", LocalChat.verifiedResidentModel());
        return out;
    }

    static boolean locked(Context c) {
        android.app.KeyguardManager lock = c.getSystemService(android.app.KeyguardManager.class);
        return lock == null || lock.isDeviceLocked() || lock.isKeyguardLocked();
    }

    static String setModel(Context context, String id) {
        if (id == null || !(id.equals(ChatModel.AUTO) || ChatModel.knownId(id))) return "UNKNOWN";
        if (!id.equals(ChatModel.AUTO)) {
            boolean present = false;
            for (ChatModel.Known k : ChatModel.KNOWN) {
                java.io.File f = ChatModel.fileOf(context, k);
                if (ChatModel.idOf(k).equals(id) && f != null && f.isFile() && f.length() == k.size()) present = true;
            }
            if (!present) return "MISSING";
        }
        ChatModel.setPreferred(context, id);
        LocalChat.releaseChatModel(); // the next answer loads the chosen model
        return "OK";
    }

    /** A paused preference or accepted start request is not proof of a working recorder. */
    static String mic(Context context, boolean pause) {
        if (locked(context)) return "LOCKED";
        if (!HaleyBackgroundWakeService.ownerWantsOn(context)) return "OFF";
        final boolean held = HaleyBackgroundWakeService.paused(context);
        if (pause) {
            if (held) return "ALREADY";
            return HaleyBackgroundWakeService.pause(context) ? "PAUSED" : "PAUSED_NOW";
        }
        if (!held) return HaleyBackgroundWakeService.listeningPhase(context);
        if (!HaleyBackgroundWakeService.resume(context)) return "PAUSE_HELD";
        return HaleyBackgroundWakeService.running() ||
                HaleyBackgroundWakeService.startFromAssistant(context, "explicit resume")
                ? "RESUMING" : "NEEDS_WAKE_SCREEN";
    }
}
