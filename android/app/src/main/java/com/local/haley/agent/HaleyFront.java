package com.local.haley.agent;

import android.app.Activity;
import android.app.Application;
import android.os.Bundle;

/**
 * Whether one of Haley's own activities is really in front (resumed), counted in this process.
 * The graphics chip is used only then. Owner's phone, Dec 10: a typed request from the card
 * left the launcher in front while the process still counted as foreground, the chat model
 * started on the graphics chip, and the phone killed Haley at once (3 of 3).
 */
public final class HaleyFront {
    private static volatile int resumed;
    private static volatile int leaves;
    private static volatile boolean installed;
    private static final android.os.Handler main = new android.os.Handler(android.os.Looper.getMainLooper());

    private HaleyFront() {}

    public static void install(Application app) {
        if (installed) return;
        installed = true;
        app.registerActivityLifecycleCallbacks(new Application.ActivityLifecycleCallbacks() {
            @Override public void onActivityResumed(Activity a) { if (!passing(a)) { resumed++; HaleyBubble.look(); } }
            @Override public void onActivityPaused(Activity a) {
                if (passing(a)) return;
                if (!a.isFinishing()) leaves++;
                if (resumed > 0) resumed--;
                HaleyBubble.look();
                // Haley's last screen went away (another app was opened, the card closed): a chat
                // model kept on the graphics chip is freed at once. The phone killed Haley one
                // second after she left the front holding it (Dec 10, 7:11 PM). A move between two
                // of her own screens resumes the next one first or within this short wait.
                if (resumed == 0) {
                    // A model in the middle of loading or answering cannot be stopped safely: her
                    // card, or only its line, stays on the screen until the model is done.
                    // A warm-up nobody is waiting for is simply called off.
                    if (LocalChat.warmingUp()) {
                        main.postDelayed(() -> {
                            if (resumed == 0 && LocalChat.stopWarming())
                                HaleyAssistantSessionService.panelLog("left the front: the model's warm-up is called off");
                        }, 150);
                    } else if (LocalChat.modelBusy()) {
                        if (!HaleyAssistantSessionService.windowUp()) HaleyAssistantSessionService.panelLog("left the front while a model is busy");
                        HaleyAssistantSessionService.holdOn(a.getApplicationContext(), 0);
                    }
                    main.postDelayed(HaleyFront::freeWhenIdle, 120);
                }
            }
            @Override public void onActivityCreated(Activity a, Bundle b) {}
            @Override public void onActivityStarted(Activity a) {}
            @Override public void onActivityStopped(Activity a) {}
            @Override public void onActivitySaveInstanceState(Activity a, Bundle b) {}
            @Override public void onActivityDestroyed(Activity a) {}
        });
    }

    /** Frees a chat model held on the graphics chip once Haley is off the front and no model call
     *  is running; while one runs it looks again every half second. */
    private static void freeWhenIdle() {
        if (resumed > 0) return;
        if (LocalChat.modelBusy()) { main.postDelayed(HaleyFront::freeWhenIdle, 500); return; }
        LocalChat.leftFront();
    }

    /** The card's typing box closes as soon as the words are sent, so it never counts as Haley in
     *  front: a picture started from it took the graphics chip and was killed when it closed. */
    private static boolean passing(Activity a) { return a.getClass().getSimpleName().equals("HaleyPanelInputActivity"); }

    /** How often a screen of Haley's stopped being in front: something else came up (HaleyArrival). */
    static int leaves() { return leaves; }
    static boolean ownScreenInFront() { return installed && resumed > 0; }

    /** True when an activity of Haley's is resumed; also true where the counter was never installed. */
    static boolean activityInFront() { return !installed || resumed > 0; }
}
