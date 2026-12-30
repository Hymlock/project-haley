package com.local.haley.agent;

import android.Manifest;
import android.app.Activity;
import android.app.KeyguardManager;
import android.app.role.RoleManager;
import android.content.ActivityNotFoundException;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.hardware.SensorPrivacyManager;
import android.media.AudioManager;
import android.net.Uri;
import android.os.Build;
import android.provider.Settings;
import android.service.voice.VoiceInteractionService;
import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodChannel;
import java.util.HashMap;
import java.util.Map;

/**
 * Read-only voice readiness. Reports only what ordinary Android APIs state:
 * nothing records, nothing runs in the background, and no setting is changed.
 * The only side effect offered is opening a standard Settings screen when the
 * owner taps a button on the visible, focused, unlocked app.
 */
public final class HaleyVoiceReadiness {
    /** Injected readings: production reads Android, host tests pass a fake. Null means unknown. */
    public interface Probe {
        int sdk();
        Boolean voiceInteractionActive();
        Boolean assistantRoleHeld();
        boolean micPermissionGranted();
        boolean hasMicrophoneFeature();
        Boolean microphoneMuted();
        Boolean privacyToggleSupported();
        boolean voiceBundlePresent();
        String wakeLabel();
        boolean deviceLocked();
        /** The owner's background wake choice (on unless turned off). */
        boolean wakeOwnerOn();
        /** Paused from the notification, the tile or by voice. */
        boolean wakePaused();
        /** The wake service is up and not stopped. */
        boolean wakeRunning();
        /** The owner's "Listen while locked" switch (screen off or locked). */
        boolean lockedWakeOn();
        /** Media volume Haley's replies play at, and its maximum; null when unreadable. */
        Integer speechVolume();
        Integer speechVolumeMax();
    }

    static final String CHANNEL = "com.local.haley/voice_readiness";
    private static final String ASSISTANT = "com.local.haley.agent.HaleyAssistantService";

    private HaleyVoiceReadiness() {}

    /** Pure mapping from readings to the channel's fixed vocabulary. */
    public static Map<String, String> read(Probe p) {
        // Lock first: a locked phone gets nothing else, and the private label is never read.
        if (p.deviceLocked()) return lockedOnly();
        Map<String, String> out = new HashMap<>();
        out.put("schema", "1");
        Boolean service = safe(p::voiceInteractionActive);
        Boolean role = p.sdk() >= 29 ? safe(p::assistantRoleHeld) : null;
        String assistant;
        if (service == null && role == null) assistant = "unknown";
        else if (service != null && role != null && !service.equals(role)) assistant = "mismatch";
        else assistant = Boolean.TRUE.equals(service != null ? service : role) ? "selected" : "notSelected";
        out.put("assistantRole", assistant);
        out.put("micPermission", p.micPermissionGranted() ? "granted" : "denied");
        out.put("micHardware", p.hasMicrophoneFeature() ? "present" : "absent");
        Boolean muted = safe(p::microphoneMuted);
        out.put("micMute", muted == null ? "unknown" : muted ? "muted" : "notMuted");
        String toggle;
        if (p.sdk() < 31) toggle = "notOnThisAndroid";
        else {
            Boolean supported = safe(p::privacyToggleSupported);
            // Apps can learn that the toggle exists, not whether it is on.
            toggle = supported == null ? "unknown" : supported ? "stateNotReadable" : "notOnThisDevice";
        }
        out.put("micPrivacyToggle", toggle);
        out.put("voiceBundle", p.voiceBundlePresent() ? "present" : "absent");
        String label = p.voiceBundlePresent() ? p.wakeLabel() : null;
        out.put("wakePhrase", label == null || label.isBlank() || label.length() > 100 ? "" : label);
        // Real wake state (Dec 30: these rows were fixed text saying "not available" while the
        // service was running on the owner's phone).
        String wake;
        if (!p.wakeOwnerOn()) wake = "off";
        else if (p.wakePaused()) wake = "paused";
        else wake = p.wakeRunning() ? "listening" : "notRunning";
        out.put("backgroundWake", wake);
        out.put("lockedWake", p.lockedWakeOn() ? "on" : "off");
        Integer volume = p.speechVolume(), max = p.speechVolumeMax();
        if (volume != null && max != null && max > 0) {
            out.put("speechVolume", String.valueOf(Math.max(0, Math.min(volume, max))));
            out.put("speechVolumeMax", String.valueOf(max));
        }
        // Locked while reading: drop everything, label included.
        if (p.deviceLocked()) return lockedOnly();
        out.put("locked", "unlocked");
        return out;
    }

    static Map<String, String> lockedOnly() {
        Map<String, String> out = new HashMap<>();
        out.put("schema", "1");
        out.put("locked", "locked");
        return out;
    }

    /**
     * Re-checked on the UI thread just before the answer leaves: locked now means only the
     * locked notice; not in front now means nothing but "focus lost" (the page reads again on resume).
     */
    public static Map<String, String> deliver(Map<String, String> state, boolean lockedNow, boolean focusedNow) {
        if (state == null) return null;
        if (lockedNow || "locked".equals(state.get("locked"))) return lockedOnly();
        return focusedNow ? state : focusLost();
    }

    static Map<String, String> focusLost() {
        Map<String, String> out = new HashMap<>();
        out.put("schema", "1");
        out.put("locked", "unlocked");
        out.put("focus", "lost");
        return out;
    }

    private interface Reading { Boolean get(); }

    private static Boolean safe(Reading r) {
        try { return r.get(); } catch (RuntimeException | LinkageError unknown) { return null; }
    }

    /** Production readings from ordinary, unprivileged Android APIs. */
    static final class AndroidProbe implements Probe {
        private final Context app;
        AndroidProbe(Context context) { app = context.getApplicationContext(); }

        @Override public int sdk() { return Build.VERSION.SDK_INT; }

        @Override public Boolean voiceInteractionActive() {
            return VoiceInteractionService.isActiveService(app, new ComponentName(app.getPackageName(), ASSISTANT));
        }

        @Override public Boolean assistantRoleHeld() {
            if (Build.VERSION.SDK_INT < 29) return null;
            RoleManager roles = app.getSystemService(RoleManager.class);
            if (roles == null || !roles.isRoleAvailable(RoleManager.ROLE_ASSISTANT)) return null;
            return roles.isRoleHeld(RoleManager.ROLE_ASSISTANT);
        }

        @Override public boolean micPermissionGranted() {
            return app.checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED;
        }

        @Override public boolean hasMicrophoneFeature() {
            return app.getPackageManager().hasSystemFeature(PackageManager.FEATURE_MICROPHONE);
        }

        @Override public Boolean microphoneMuted() {
            AudioManager audio = app.getSystemService(AudioManager.class);
            return audio == null ? null : audio.isMicrophoneMute();
        }

        @Override public Boolean privacyToggleSupported() {
            if (Build.VERSION.SDK_INT < 31) return null;
            SensorPrivacyManager privacy = app.getSystemService(SensorPrivacyManager.class);
            return privacy == null ? null : privacy.supportsSensorToggle(SensorPrivacyManager.Sensors.MICROPHONE);
        }

        @Override public boolean voiceBundlePresent() {
            try {
                Class.forName("com.local.haley.agent.PackagedVoiceSession");
                return true;
            } catch (ClassNotFoundException | LinkageError absent) {
                return false;
            }
        }

        /** The saved label only: reads one small private file, never the microphone. */
        @Override public String wakeLabel() {
            try {
                HaleyVisibleVoice.WakeTrial reader = Class.forName("com.local.haley.agent.PackagedWakeTrial")
                        .asSubclass(HaleyVisibleVoice.WakeTrial.class).getConstructor(Context.class)
                        .newInstance(app);
                return reader.available() ? reader.activeLabel() : null;
            } catch (ReflectiveOperationException | RuntimeException | LinkageError unavailable) {
                return null;
            }
        }

        @Override public boolean deviceLocked() {
            KeyguardManager keyguard = app.getSystemService(KeyguardManager.class);
            return keyguard == null || keyguard.isDeviceLocked();
        }

        @Override public boolean wakeOwnerOn() { return HaleyBackgroundWakeService.ownerWantsOn(app); }
        @Override public boolean wakePaused() { return HaleyBackgroundWakeService.paused(app); }
        @Override public boolean wakeRunning() { return HaleyBackgroundWakeService.running(); }
        @Override public boolean lockedWakeOn() { return HaleyBackgroundWakeService.lockedWake(app); }

        @Override public Integer speechVolume() {
            AudioManager audio = app.getSystemService(AudioManager.class);
            return audio == null ? null : audio.getStreamVolume(AudioManager.STREAM_MUSIC);
        }

        @Override public Integer speechVolumeMax() {
            AudioManager audio = app.getSystemService(AudioManager.class);
            return audio == null ? null : audio.getStreamMaxVolume(AudioManager.STREAM_MUSIC);
        }
    }

    public static void register(Activity activity, BinaryMessenger messenger) {
        new MethodChannel(messenger, CHANNEL).setMethodCallHandler((call, result) -> {
            switch (call.method) {
                case "status":
                    // Checked before anything private is read; checked again before delivery.
                    boolean focused = !activity.isFinishing() && activity.hasWindowFocus();
                    if (lockedNow(activity) || !focused) {
                        result.success(lockedNow(activity) ? lockedOnly() : focusLost());
                        return;
                    }
                    new Thread(() -> {
                        Map<String, String> state;
                        try { state = read(new AndroidProbe(activity)); }
                        catch (RuntimeException | LinkageError failure) { state = null; }
                        final Map<String, String> read = state;
                        activity.runOnUiThread(() -> result.success(deliver(read, lockedNow(activity),
                                !activity.isFinishing() && activity.hasWindowFocus())));
                    }, "haley-voice-readiness").start();
                    return;
                case "openSettings":
                    result.success(call.arguments instanceof String target && openSettings(activity, target));
                    return;
                default:
                    result.notImplemented();
            }
        });
    }

    private static boolean lockedNow(Activity activity) {
        KeyguardManager keyguard = activity.getSystemService(KeyguardManager.class);
        return keyguard == null || keyguard.isDeviceLocked();
    }

    /** Owner-tapped only: opens a standard screen; the owner decides there. */
    static boolean openSettings(Activity activity, String target) {
        if (lockedNow(activity) || activity.isFinishing() || !activity.hasWindowFocus())
            return false;
        Intent[] choices;
        switch (target) {
            case "assistant":
                choices = new Intent[] {
                    new Intent(Settings.ACTION_VOICE_INPUT_SETTINGS),
                    new Intent(Settings.ACTION_MANAGE_DEFAULT_APPS_SETTINGS)
                };
                break;
            case "sound":
                choices = new Intent[] { new Intent(Settings.ACTION_SOUND_SETTINGS) };
                break;
            case "appDetails":
                choices = new Intent[] {
                    new Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                        Uri.fromParts("package", activity.getPackageName(), null))
                };
                break;
            default:
                return false;
        }
        for (Intent intent : choices) {
            try {
                activity.startActivity(intent);
                return true;
            } catch (ActivityNotFoundException missing) {
                // Some vendors omit a screen; try the next standard one.
            } catch (SecurityException refused) {
                return false;
            }
        }
        return false;
    }
}
