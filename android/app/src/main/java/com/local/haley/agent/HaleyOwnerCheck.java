package com.local.haley.agent;

import android.app.Activity;
import android.app.KeyguardManager;
import android.content.Context;
import android.content.Intent;
import android.hardware.biometrics.BiometricManager;
import android.hardware.biometrics.BiometricPrompt;
import android.os.Build;
import android.os.Bundle;
import android.os.CancellationSignal;
import android.os.SystemClock;

import java.util.function.Consumer;

import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodChannel;

/**
 * "Is it you?" before the most private things: Android's own fingerprint, face or screen-lock
 * question over whatever is in front. Haley never sees the finger, face or PIN, only the answer.
 * See lib/services/haley_owner_check.dart for what asks for it.
 */
public final class HaleyOwnerCheck {
    private HaleyOwnerCheck() { }

    /** The one question that may be up; an older screen can never answer for a newer one. */
    private static final class Attempt {
        final long id;
        final String owner;
        final Consumer<String> done;
        Attempt(long id, String owner, Consumer<String> done) { this.id = id; this.owner = owner; this.done = done; }
    }
    static final long WAIT = 60_000;
    private static Attempt open;
    private static long openedAt;
    /** The attempt whose screen did come up. */
    private static long shown;
    private static long last = System.currentTimeMillis();

    public static void register(Context context, BinaryMessenger messenger, String owner) {
        // An engine started again must not get an answer meant for the old one.
        if (open != null && open.owner.equals(owner)) { open = null; HaleyAssistantSessionService.away(false); }
        new MethodChannel(messenger, "haley/owner_check").setMethodCallHandler((call, result) -> {
            switch (call.method) {
                case "available" -> result.success(secured(context));
                // Only the owner's own copy is built so that it may press Android's permission box.
                case "ownCopy" -> result.success(context.getResources().getBoolean(com.privateagent.private_agent.R.bool.haley_own_copy));
                case "ask" -> ask(context, owner, String.valueOf((Object) call.argument("what")), result::success);
                default -> result.notImplemented();
            }
        });
    }

    /** The owner chose saying it twice over the phone's lock, for buying (owner, Dec 12: a choice, never the default). */
    static boolean twice(Context c) {
        return c.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE).getBoolean("flutter.haley_buy_twice", false);
    }

    /** As the same answers in haley_owner_check.dart. */
    static String refused(String answer) {
        return switch (String.valueOf(answer)) {
            case "NO" -> "I couldn't check it was you, so I left it.";
            case "NONE" -> "Your phone has no screen lock, so I cannot check it is you. Set one in Android settings, then ask again.";
            case "LOCKED" -> "Unlock your phone first, then ask again.";
            case "BUSY" -> "Android is still asking about something else. Answer that first.";
            default -> "The check did not open, so I left it.";
        };
    }

    private static KeyguardManager guard(Context c) { return c.getSystemService(KeyguardManager.class); }

    /** The phone has a PIN, pattern or password; fingerprints and faces need one too. */
    private static boolean secured(Context c) {
        KeyguardManager k = guard(c);
        return k != null && k.isDeviceSecure();
    }

    private static boolean locked(Context c) {
        KeyguardManager k = guard(c);
        return k == null || k.isDeviceLocked() || k.isKeyguardLocked();
    }

    /** Main thread. done gets OK, NO (the owner backed out), NONE (no screen lock), LOCKED, BUSY or FAILED. */
    static void ask(Context c, String owner, String what, Consumer<String> done) {
        String no = !secured(c) ? "NONE" : locked(c) ? "LOCKED" : null;
        if (no == null && open != null && SystemClock.elapsedRealtime() - openedAt < WAIT + 5_000) no = "BUSY";
        if (no != null) { done.accept(no); return; }
        if (open != null) finish(open.id, "NO");
        final long id = ++last;
        open = new Attempt(id, owner, done);
        openedAt = SystemClock.elapsedRealtime();
        HaleyAssistantSessionService.away(true);
        try {
            c.startActivity(new Intent(c, Ask.class).putExtra("attempt", id).putExtra("what", what)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_MULTIPLE_TASK | Intent.FLAG_ACTIVITY_NO_ANIMATION));
        } catch (RuntimeException blocked) { finish(id, "FAILED"); return; }
        // Android may drop the start without a word: then her card comes back and nothing is done.
        new android.os.Handler(android.os.Looper.getMainLooper()).postDelayed(() -> {
            if (shown != id && open != null && open.id == id) {
                HaleyDiagnostics.line("owner check never opened");
                finish(id, "FAILED");
            }
        }, 4_000);
    }

    private static void finish(long id, String answer) {
        Attempt a = open;
        if (a == null || a.id != id) return;
        open = null;
        HaleyAssistantSessionService.away(false);
        a.done.accept(answer);
    }

    /** Holds Android's question. Nothing of its own is drawn. */
    public static final class Ask extends Activity {
        private final CancellationSignal stop = new CancellationSignal();
        private long attempt;
        private boolean told, again;
        private long askedAt;

        @Override protected void onCreate(Bundle saved) {
            super.onCreate(saved);
            attempt = getIntent().getLongExtra("attempt", -1);
            if (open == null || open.id != attempt) { finish(); return; }
            shown = attempt;
            // Made again by Android: the question that was up has gone with the old screen.
            if (saved != null && Build.VERSION.SDK_INT >= 30) { tell("NO"); return; }
            if (saved != null) return;
            String what = getIntent().getStringExtra("what");
            try {
                if (Build.VERSION.SDK_INT >= 30) prompt(what);
                else startActivityForResult(guard(this).createConfirmDeviceCredentialIntent("Check it's you", what), 1);
                // What was asked for is soon out of date: the question does not wait for ever.
                getWindow().getDecorView().postDelayed(() -> {
                    if (told || isFinishing()) return;
                    stop.cancel();
                    finishActivity(1);
                    tell("NO");
                }, WAIT);
            } catch (RuntimeException failed) { tell("FAILED"); }
        }

        @android.annotation.TargetApi(30)
        private void prompt(String what) {
            askedAt = SystemClock.elapsedRealtime();
            new BiometricPrompt.Builder(this)
                    .setTitle("Check it's you")
                    .setSubtitle(what)
                    .setConfirmationRequired(false)
                    .setAllowedAuthenticators(BiometricManager.Authenticators.BIOMETRIC_WEAK
                            | BiometricManager.Authenticators.DEVICE_CREDENTIAL)
                    .build()
                    .authenticate(stop, getMainExecutor(), new BiometricPrompt.AuthenticationCallback() {
                        @Override public void onAuthenticationSucceeded(BiometricPrompt.AuthenticationResult r) { tell("OK"); }
                        @Override public void onAuthenticationError(int code, CharSequence why) {
                            // Android takes its question down when the app behind is still coming to the
                            // front (emulator, Dec 12: one time in five). Gone before anyone could have
                            // answered, it is asked once more. It comes with the owner's own cancel code, so
                            // only the time tells: it was gone after 0.6 s, with the question still sliding in.
                            if (!again && !told && !isFinishing() && !stop.isCanceled() && SystemClock.elapsedRealtime() - askedAt < 1_000
                                    && (code == BiometricPrompt.BIOMETRIC_ERROR_USER_CANCELED || code == BiometricPrompt.BIOMETRIC_ERROR_CANCELED)) {
                                again = true;
                                HaleyDiagnostics.line("owner check taken down, asked again");
                                getWindow().getDecorView().postDelayed(() -> {
                                    if (told || isFinishing()) return;
                                    try { prompt(what); } catch (RuntimeException failed) { tell("FAILED"); }
                                }, 400);
                                return;
                            }
                            tell(code == BiometricPrompt.BIOMETRIC_ERROR_USER_CANCELED || code == BiometricPrompt.BIOMETRIC_ERROR_CANCELED
                                    ? "NO" : "FAILED");
                        }
                        // One wrong finger is not an answer: Android lets the owner try again.
                    });
        }

        @Override protected void onActivityResult(int request, int code, Intent data) {
            super.onActivityResult(request, code, data);
            tell(code == RESULT_OK ? "OK" : "NO");
        }

        private void tell(String answer) {
            if (told) return;
            told = true;
            // Locked while it was up: what it was for does not go ahead.
            String now = answer.equals("OK") && locked(this) ? "LOCKED" : answer;
            HaleyDiagnostics.init(this);
            HaleyDiagnostics.line("owner check " + now);
            HaleyOwnerCheck.finish(attempt, now);
            finish();
        }

        @Override protected void onDestroy() {
            if (isFinishing() && !told) { stop.cancel(); HaleyOwnerCheck.finish(attempt, "NO"); }
            super.onDestroy();
        }
    }
}
