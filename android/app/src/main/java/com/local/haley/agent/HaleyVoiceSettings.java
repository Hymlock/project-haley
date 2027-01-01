package com.local.haley.agent;

import android.content.Context;
import android.os.Handler;
import android.os.Looper;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;
import java.util.Map;

/**
 * The settings of her voice, on com.local.haley/local_voice. They need no window, so her screen's
 * engine and the card's engine answer them with the same code: a setting asked for by voice works
 * on the card (owner, Dec 12: "full voice pathing").
 */
public final class HaleyVoiceSettings {
    private HaleyVoiceSettings() {}

    /** The card's engine: only the settings; the rest of the channel belongs to her screen. */
    public static void register(Context app, io.flutter.plugin.common.BinaryMessenger messenger) {
        new MethodChannel(messenger, "com.local.haley/local_voice").setMethodCallHandler((call, result) -> {
            if (!handle(app, call, result)) result.notImplemented();
        });
    }

    /** True when the call was one of these and has its answer. */
    static boolean handle(Context c, MethodCall call, MethodChannel.Result result) {
        switch (call.method) {
            case "voices":
                result.success(HaleyVoiceChoice.list(c));
                return true;
            case "setVoice":
                result.success(call.arguments instanceof String voiceId && HaleyVoiceChoice.set(c, voiceId));
                return true;
            case "wakeLearning": {
                // Read-only; the word comes from the committed preference, never from the caller.
                new Thread(() -> {
                    Map<String, Object> state = HaleyWakeLearning.status(c);
                    new Handler(Looper.getMainLooper()).post(() -> result.success(state));
                }, "haley-wake-learning").start();
                return true;
            }
            case "wakeClips": case "wakeClip": {
                new Thread(() -> {
                    Object out = null;
                    try {
                        out = call.method.equals("wakeClips") ? HaleyWakeLearning.clips(c) : HaleyWakeLearning.clipWav(c, String.valueOf(call.arguments));
                    } catch (RuntimeException unreadable) { /* the export says which ones it could not copy */ }
                    Object got = out;
                    new Handler(Looper.getMainLooper()).post(() -> result.success(got));
                }, "haley-wake-learning").start();
                return true;
            }
            case "wakeLearningAction": {
                if (!(call.arguments instanceof String action)) {
                    result.success(false);
                    return true;
                }
                new Thread(() -> {
                    boolean done = HaleyWakeLearning.act(c, action);
                    new Handler(Looper.getMainLooper()).post(() -> result.success(done));
                }, "haley-wake-learning").start();
                return true;
            }
            case "lockedWake":
                result.success(HaleyBackgroundWakeService.lockedWake(c));
                return true;
            case "edgeGlow":
                result.success(HaleyBackgroundWakeService.edgeGlow(c));
                return true;
            case "setEdgeGlow":
                HaleyBackgroundWakeService.setEdgeGlow(c, Boolean.TRUE.equals(call.arguments));
                result.success(true);
                return true;
            case "bargeIn":
                result.success(HaleyBackgroundWakeService.bargeIn(c));
                return true;
            case "setBargeIn":
                HaleyBackgroundWakeService.setBargeIn(c, Boolean.TRUE.equals(call.arguments));
                result.success(true);
                return true;
            case "followUp":
                result.success(HaleyBackgroundWakeService.followUp(c).state());
                return true;
            case "setFollowUp": {
                // {mode, seconds, unlocked, quiet, working, forget}: whatever is given.
                HaleyFollowUp f = HaleyBackgroundWakeService.followUp(c);
                if (call.argument("mode") instanceof String m)
                    try { f.mode(HaleyFollowUp.Mode.valueOf(m)); } catch (IllegalArgumentException unknown) { }
                if (call.argument("seconds") instanceof Number n) f.seconds(n.intValue());
                for (String when : new String[] {"unlocked", "quiet", "working", "askFirst"})
                    if (call.argument(when) instanceof Boolean on) f.when(when, on);
                if (Boolean.TRUE.equals(call.argument("forget"))) f.forget();
                result.success(f.state());
                return true;
            }
            case "softwareEcho":
                result.success(java.util.Map.of("on", HaleyApm.on(c), "available", HaleyApm.available()));
                return true;
            case "setSoftwareEcho":
                HaleyApm.setOn(c, Boolean.TRUE.equals(call.arguments));
                result.success(true);
                return true;
            case "playbackSound":
                result.success(java.util.Map.of("on", HaleyPlaybackSound.on(c), "held", HaleyPlaybackSound.held(), "running", HaleyPlaybackSound.running(),
                        "available", HaleyApm.available() && android.os.Build.VERSION.SDK_INT >= 29));
                return true;
            case "setPlaybackSound":
                HaleyPlaybackSound.setOn(c, Boolean.TRUE.equals(call.arguments));
                result.success(true);
                return true;
            case "backgroundTools":
                result.success(HaleyBackgroundWakeService.backgroundTools(c));
                return true;
            case "setBackgroundTools":
                HaleyBackgroundWakeService.setBackgroundTools(c, Boolean.TRUE.equals(call.arguments));
                result.success(true);
                return true;
            case "processorOnly":
                result.success(HaleyEngine.processorOnly(c));
                return true;
            case "setProcessorOnly":
                HaleyEngine.setProcessorOnly(c, Boolean.TRUE.equals(call.arguments));
                result.success(true);
                return true;
            case "engineContext":
                result.success(HaleyEngine.contextTokens(c)); return true;
            case "engineTemperature":
                result.success(HaleyEngine.temperature(c)); return true;
            case "setEngineContext":
            case "setEngineTemperature":
                try {
                    if (!(call.arguments instanceof Integer value)) throw new IllegalArgumentException();
                    if (call.method.equals("setEngineContext")) HaleyEngine.contextTokens(c, value);
                    else HaleyEngine.temperature(c, value);
                    result.success(true);
                } catch (IllegalArgumentException e) { result.error("INVALID", "Outside engine range", null); }
                return true;
            case "engineCores":
                result.success(HaleyEngine.cores(c));
                return true;
            case "setEngineCores":
                HaleyEngine.setCores(c, call.arguments instanceof Number n ? n.intValue() : 0);
                result.success(true);
                return true;
            case "engine": {
                final Context app = c.getApplicationContext();
                new Thread(() -> {
                    java.util.Map<String, Object> now = HaleyEngine.status(app);
                    new android.os.Handler(android.os.Looper.getMainLooper()).post(() -> result.success(now));
                }, "haley-engine").start();
                return true;
            }
            case "closeApps":
                result.success(java.util.Map.of("allowed", HaleyBackgroundWakeService.canCloseApps(c),
                        "on", HaleyBackgroundWakeService.closeApps(c)));
                return true;
            case "setCloseApps":
                HaleyBackgroundWakeService.setCloseApps(c, Boolean.TRUE.equals(call.arguments));
                result.success(true);
                return true;
            case "setPersona":
                // The owner's personality settings, for the wake panel's replies.
                c.getSharedPreferences("haley_wake", Context.MODE_PRIVATE).edit()
                        .putString("persona", call.arguments instanceof String ? (String) call.arguments : "").apply();
                result.success(true);
                return true;
            case "setLockedWake":
                HaleyBackgroundWakeService.setLockedWake(c, Boolean.TRUE.equals(call.arguments));
                result.success(true);
                return true;
            default:
                return false;
        }
    }
}
