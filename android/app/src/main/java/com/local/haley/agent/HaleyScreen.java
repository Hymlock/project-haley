package com.local.haley.agent;

import android.content.Context;
import android.content.Intent;

/**
 * The only way to Haley's own screen. There is one of it: the activity is singleTask, so Android
 * brings the open one forward, and nothing here may ask for a task of its own (owner, Dec 12: "make
 * sure it is not possible for multiple copies of Haley to open at the same time").
 */
public final class HaleyScreen {
    private HaleyScreen() {}

    /** Opens, or comes back to, her screen. Null only when Android has no launcher entry for her. */
    public static Intent intent(Context c) {
        Intent open = c.getPackageManager().getLaunchIntentForPackage(c.getPackageName());
        return open == null ? null : one(open);
    }

    static Intent one(Intent open) {
        open.removeFlags(Intent.FLAG_ACTIVITY_MULTIPLE_TASK | Intent.FLAG_ACTIVITY_NEW_DOCUMENT);
        return open.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
    }

    static boolean is(Context c, Intent open) {
        if (open == null) return false;
        Intent hers = intent(c);
        return hers != null && hers.getComponent() != null && (hers.getComponent().equals(open.getComponent())
                || open.getComponent() == null && c.getPackageName().equals(open.getPackage()) && Intent.ACTION_MAIN.equals(open.getAction()));
    }

    /** Copies of her left in the open apps by an older build go: this is the one. */
    public static void only(android.app.Activity here) {
        try {
            for (android.app.ActivityManager.AppTask t : here.getSystemService(android.app.ActivityManager.class).getAppTasks()) {
                var info = t.getTaskInfo();
                if (info == null || info.taskId == here.getTaskId() || info.persistentId == here.getTaskId()) continue;
                var base = info.baseIntent.getComponent();
                if (info.numActivities == 0 || base != null && base.getClassName().equals(here.getClass().getName())) t.finishAndRemoveTask();
            }
        } catch (RuntimeException gone) { } // a task that closed while this looked
    }
}
