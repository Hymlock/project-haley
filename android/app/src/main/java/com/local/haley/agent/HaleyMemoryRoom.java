package com.local.haley.agent;

import android.app.ActivityManager;
import android.app.ApplicationExitInfo;
import android.content.Context;
import android.os.Build;
import java.util.List;

/**
 * Whether this phone can keep Haley's chat model loaded through Android's "memory is running low"
 * notes while one of her screens is in front (RedMagic, Dec 30: freeing it on every note gave a cold
 * load every 20 to 60 seconds). Decided from what the phone can take, not its brand: at least 12 GB
 * of memory, and no kill of Haley in front since this version was installed. Weaker phones, and a
 * phone that has killed her in front, keep the old rule: free it on the first note.
 */
final class HaleyMemoryRoom {
    private HaleyMemoryRoom() {}

    private static final long ENOUGH_BYTES = 12L * 1024 * 1024 * 1024;
    private static volatile Boolean holds;

    /** True when a note short of TRIM_MEMORY_COMPLETE may be ignored while Haley is in front. */
    static boolean holdsInFront(Context context) {
        Boolean known = holds;
        if (known == null) holds = known = decide(context.getApplicationContext());
        return known && HaleyFront.ownScreenInFront();
    }

    private static boolean decide(Context context) {
        try {
            ActivityManager am = context.getSystemService(ActivityManager.class);
            if (am == null) return false;
            ActivityManager.MemoryInfo info = new ActivityManager.MemoryInfo();
            am.getMemoryInfo(info);
            if (info.totalMem < ENOUGH_BYTES) return false;
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return false; // no exit records: the old rule
            long installed = context.getPackageManager()
                    .getPackageInfo(context.getPackageName(), 0).lastUpdateTime;
            List<ApplicationExitInfo> exits = am.getHistoricalProcessExitReasons(null, 0, 0);
            for (ApplicationExitInfo exit : exits) {
                if (exit.getTimestamp() < installed) continue;
                boolean killed = exit.getReason() == ApplicationExitInfo.REASON_LOW_MEMORY
                        || exit.getReason() == ApplicationExitInfo.REASON_CRASH_NATIVE
                        || exit.getReason() == ApplicationExitInfo.REASON_OTHER
                        || (exit.getReason() == ApplicationExitInfo.REASON_SIGNALED && exit.getStatus() == 9);
                if (killed && exit.getImportance()
                        <= ActivityManager.RunningAppProcessInfo.IMPORTANCE_FOREGROUND) return false;
            }
            return true;
        } catch (Exception unknown) {
            return false;
        }
    }
}
