package com.local.haley.agent;

import java.util.function.BooleanSupplier;
import java.util.function.Consumer;

/** Takes the wake card out of the way for a moment, and always brings it back. */
public final class HaleyCardCover {
    /** Which step aside is the latest: an earlier one ending late does not end it. Main thread only. */
    private static int aside;

    private HaleyCardCover() { }

    /** Her card is open, and then it is the window in use. */
    public static boolean up() { return HaleyAssistantSessionService.open(); }

    /** {@code shot} gets the step that brings the card back; three seconds later it is back anyway. */
    public static void around(Consumer<Runnable> shot) {
        // Only the latest cover brings the card back, once: an earlier one's three seconds running
        // out, or its picture finishing late, no longer shows the card in the middle of a newer one.
        final int mine = ++covers;
        final boolean[] done = {false};
        final Runnable[] self = new Runnable[1];
        final Runnable back = () -> {
            if (done[0]) return;
            done[0] = true;
            main.removeCallbacks(self[0]); // only its own way back: a newer cover keeps its own
            if (mine == covers) HaleyAssistantSessionService.uncover();
        };
        self[0] = back;
        main.postDelayed(back, 3000);
        HaleyAssistantSessionService.cover(() -> shot.accept(() -> main.post(back)));
    }

    /** Which cover is the latest. Main thread only. */
    private static int covers;

    /** A picture of hers stands over everything: the card is out of sight and takes no touch, and goes on hearing and speaking. */
    static volatile boolean standing;

    /** Haley's camera is filming (told by the camera on Start and Finalize): "stop recording" is its. */
    public static volatile boolean filming;

    public static void away(boolean gone) {
        standing = gone;
        HaleyAssistantSessionService.away(gone);
    }

    /** {@code then} runs once Screen Control can see the app under the card, and gets the step that ends it; {@code whole}: what is right under it too. */
    public static void seen(android.content.Context context, boolean whole, Consumer<Runnable> then) {
        if (whole) HaleyScreenVision.seenWhole(context, then); else HaleyScreenVision.seen(context, then);
    }

    /**
     * The card takes touches over the whole screen (a tap outside closes it), and Android does not
     * tell Screen Control about a window that is fully covered: reading the screen and scrolling
     * never found the app under the card. Here it claims only its own space, still in sight, until
     * {@code seen} (at most a second); with {@code whole} it claims nothing, so that what is right
     * under it can be pressed too. Then {@code then} gets the step that ends it.
     */
    public static void aside(boolean whole, BooleanSupplier seen, Consumer<Runnable> then) {
        HaleyAssistantSessionService.touches(false, whole);
        final int mine = ++aside;
        final Runnable back = () -> { if (mine == aside) HaleyAssistantSessionService.touches(true); };
        if (waiting != null) main.removeCallbacks(waiting);
        waiting = back;
        main.postDelayed(back, 3000);
        final long until = android.os.SystemClock.elapsedRealtime() + 1000;
        main.post(new Runnable() {
            @Override public void run() {
                if (!seen.getAsBoolean() && android.os.SystemClock.elapsedRealtime() < until) { main.postDelayed(this, 60); return; }
                then.accept(back);
            }
        });
    }

    private static final android.os.Handler main = new android.os.Handler(android.os.Looper.getMainLooper());
    private static Runnable waiting; // the latest way back, on the main thread

    /** A step under the card that is still going (a long scroll): the card stays aside three seconds more. */
    static void stillAside() {
        main.post(() -> {
            if (waiting == null || !main.hasCallbacks(waiting)) return;
            main.removeCallbacks(waiting);
            main.postDelayed(waiting, 3000);
        });
    }
}
