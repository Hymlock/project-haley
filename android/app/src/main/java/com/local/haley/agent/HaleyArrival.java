package com.local.haley.agent;

import android.content.Context;
import android.os.Handler;
import android.os.Looper;

import java.util.List;
import java.util.function.Consumer;
import java.util.function.Supplier;

import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodChannel;

/**
 * Whether what she opened really came to the front. Android accepts a start and says nothing when
 * no screen follows, so "opened" was said with nothing there (owner's phone, Dec 12: calendar three
 * times, pictures once). Two things show it: one of Haley's own screens that was in front stops being
 * in front, and, with Screen Control on, the app that is on top. With neither it is not known, and
 * not known is never called a failure.
 */
public final class HaleyArrival {
    private HaleyArrival() {}

    static final long LIMIT_MS = 2500;
    private static final long STEP_MS = 100;
    private static final Handler main = new Handler(Looper.getMainLooper());

    static HaleyLaunch.Mark mark() { return new HaleyLaunch.Mark(HaleyFront.ownScreenInFront(), HaleyFront.leaves(), under()); }

    /** Looks until something came up, at most {@link #LIMIT_MS}; then says what is known. Main thread. */
    static void watch(HaleyLaunch.Mark before, String wanted, Consumer<Boolean> told) {
        // Her card may be off for this moment and back the next: with a named app it steps aside all the
        // same, or "cannot tell" passed for opened (owner's phone, Dec 12: a closed Calendar).
        if (wanted == null || before.haley()
                || com.privateagent.private_agent.AgentAccessibilityService.Companion.getInstance() == null) {
            look(() -> HaleyLaunch.came(before, HaleyFront.leaves(), top(), under(), wanted), LIMIT_MS, false, told);
            return;
        }
        // Her card covers the whole screen, and Android then lists no app at all: nothing could be told,
        // and that was taken for opened (owner's phone, Dec 12). It steps aside for the look, and the
        // app seen first stands for the one that was there before.
        final String[] first = {before.top()};
        HaleyCardCover.aside(false, () -> true, back -> look(() -> {
            String under = under();
            if (first[0] == null) first[0] = under;
            return HaleyLaunch.came(new HaleyLaunch.Mark(false, before.leaves(), first[0]), HaleyFront.leaves(), top(), under, wanted);
        }, LIMIT_MS, true, came -> { back.run(); told.accept(came); }));
    }

    private static void look(Supplier<Boolean> now, long left, boolean covered, Consumer<Boolean> told) {
        Boolean came = now.get();
        if (Boolean.TRUE.equals(came) || left <= 0) {
            if (!Boolean.TRUE.equals(came))
                HaleyAssistantSessionService.panelLog("opened something: came up=" + (came == null ? "not known" : "no"));
            told.accept(came);
            return;
        }
        // Nothing to look at now or later: no reason to keep anyone waiting.
        if (came == null && !covered && top() == null) { told.accept(null); return; }
        main.postDelayed(() -> look(now, left - STEP_MS, covered, told), STEP_MS);
    }

    /** Only a call placed from the phone app in front counts, never one that rang or came from elsewhere. */
    private static void callStarted(Context context, long left, boolean phoneInFront, Consumer<Boolean> told) {
        var audio = context.getSystemService(android.media.AudioManager.class);
        int mode = audio == null ? android.media.AudioManager.MODE_NORMAL : audio.getMode();
        if (mode == android.media.AudioManager.MODE_IN_CALL) { told.accept(phoneInFront); return; }
        if (mode == android.media.AudioManager.MODE_RINGTONE || left <= 0) { told.accept(false); return; }
        String top = top();
        boolean phone = top != null && top.equals(phoneApp(context));
        main.postDelayed(() -> callStarted(context, left - 500, phone, told), 500);
    }

    private static String phoneApp(Context context) {
        var telecom = context.getSystemService(android.telecom.TelecomManager.class);
        return telecom == null ? null : telecom.getDefaultDialerPackage();
    }

    private static String top() {
        var screen = com.privateagent.private_agent.AgentAccessibilityService.Companion.getInstance();
        return screen == null ? null : screen.topApplication();
    }

    /** The app in front, or under Haley's card: never Haley herself. */
    private static String under() {
        var screen = com.privateagent.private_agent.AgentAccessibilityService.Companion.getInstance();
        return screen == null ? null : screen.packageUnderCard();
    }

    // ---- other doors into an app ----------------------------------------------------------------
    // The owner's phone takes a start of a closed Google Calendar from Haley and drops it, every time
    // (Dec 12), while the home screen's icon and the phone's shell open it. So an app that did not come
    // up is tried through the other doors, and the one that worked is used first from then on.

    /** The ways in: 1 as a home screen starts an app, 2 from Screen Control, 3 by Haley's own shell when the owner has it on. */
    static final int DOORS = 3;
    private static volatile String lastAsked;
    private static volatile long lastAskedAt;

    /** An app was asked for by name, so a look that names no app means this one. */
    static void asked(String pkg) { lastAsked = pkg; lastAskedAt = android.os.SystemClock.elapsedRealtime(); }
    private static volatile long lastCameAt;

    /** When an app was last asked for by name, or something her tools opened was seen come up (elapsed realtime), or 0. */
    static long askedAt() { return Math.max(lastAskedAt, lastCameAt); }


    private static android.content.SharedPreferences doors(Context c) { return c.getSharedPreferences("haley_doors", Context.MODE_PRIVATE); }
    /** The door that opened this app before, or 0 for the ordinary start. */
    static int known(Context c, String pkg) { return pkg == null ? 0 : doors(c).getInt(pkg, 0); }

    /** Starts [pkg] through one door; told, on the main thread, whether the start was taken. */
    static void through(Context c, String pkg, int door, Consumer<Boolean> told) {
        var launch = c.getPackageManager().getLaunchIntentForPackage(pkg);
        var screen = launch == null ? null : launch.getComponent();
        if (screen == null) { told.accept(false); return; }
        if (door == 1) {
            boolean ok;
            try {
                c.getSystemService(android.content.pm.LauncherApps.class)
                        .startMainActivity(screen, android.os.Process.myUserHandle(), null, null);
                ok = true;
            } catch (RuntimeException refused) { ok = false; }
            told.accept(ok);
            return;
        }
        if (door == 2) {
            var control = com.privateagent.private_agent.AgentAccessibilityService.Companion.getInstance();
            boolean ok = control != null;
            if (ok) try { control.startActivity(launch.addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK)); }
            catch (RuntimeException refused) { ok = false; }
            told.accept(ok);
            return;
        }
        if (!HaleyAdbShell.routeOn(c)) { told.accept(false); return; }
        new Thread(() -> {
            String out = HaleyAdbShell.run(c, "am start -a android.intent.action.MAIN -c android.intent.category.LAUNCHER -n '"
                    + screen.flattenToString().replace("'", "") + "'", 6000L);
            main.post(() -> told.accept(out != null && !out.contains("Error") && !out.contains("Exception")));
        }, "haley-open-app").start();
    }

    /** Tries the doors from [door] on until the app is up, and remembers the one that did it. */
    static void byAnotherDoor(Context c, String pkg, int door, Consumer<Boolean> told) {
        if (pkg == null || door > DOORS || pkg.equals(c.getPackageName())) { told.accept(false); return; }
        HaleyLaunch.Mark before = mark();
        through(c, pkg, door, ok -> {
            if (!ok) { byAnotherDoor(c, pkg, door + 1, told); return; }
            watch(before, pkg, came -> {
                if (Boolean.FALSE.equals(came)) { byAnotherDoor(c, pkg, door + 1, told); return; }
                HaleyAssistantSessionService.panelLog("opened by another door=" + door);
                if (came != null) doors(c).edit().putInt(pkg, door).apply();
                told.accept(true);
            });
        });
    }

    /** haley/arrival, for the places in Dart that open something: mark, start it, came. */
    public static void register(Context context, BinaryMessenger messenger) {
        new MethodChannel(messenger, "haley/arrival").setMethodCallHandler((call, result) -> {
            switch (call.method) {
                case "mark" -> {
                    HaleyLaunch.Mark m = mark();
                    result.success(java.util.Arrays.asList(m.haley(), m.leaves(), m.top()));
                }
                case "came" -> {
                    List<?> m = call.argument("mark");
                    if (m == null || m.size() != 3 || !(m.get(0) instanceof Boolean haley) || !(m.get(1) instanceof Number leaves)) {
                        result.success(null);
                        return;
                    }
                    watch(new HaleyLaunch.Mark(haley, leaves.intValue(), (String) m.get(2)), call.argument("package"), came -> {
                        if (Boolean.TRUE.equals(came)) lastCameAt = android.os.SystemClock.elapsedRealtime();
                        result.success(came);
                    });
                }
                // The app did not come up the ordinary way, or is known to need another one.
                case "known" -> result.success(known(context, call.argument("package")));
                case "again" -> {
                    String pkg = call.argument("package");
                    if (pkg == null && android.os.SystemClock.elapsedRealtime() - lastAskedAt < 15_000) pkg = lastAsked;
                    Integer door = call.argument("door");
                    byAnotherDoor(context, pkg, door == null ? 1 : Math.max(1, door), came -> {
                        if (Boolean.TRUE.equals(came)) lastCameAt = android.os.SystemClock.elapsedRealtime();
                        result.success(came);
                    });
                }
                // The dialer is open with a number: did the owner press call in the next two minutes?
                case "callStarted" -> callStarted(context, 120_000, false, result::success);
                default -> result.notImplemented();
            }
        });
    }
}
