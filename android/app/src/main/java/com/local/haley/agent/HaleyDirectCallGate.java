package com.local.haley.agent;

import android.content.Context;
import android.content.pm.PackageManager;
import java.util.function.BooleanSupplier;

/** Final check for a Home call; the earlier tool result is not a live grant. */
final class HaleyDirectCallGate {
    private HaleyDirectCallGate() {}

    static boolean allowed(Context context, Object requested) {
        return allowed(requested,
                () -> context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
                        .getBoolean("flutter.haley_call_direct", false),
                () -> context.checkSelfPermission(android.Manifest.permission.CALL_PHONE)
                        == PackageManager.PERMISSION_GRANTED);
    }

    static boolean allowed(Object requested, BooleanSupplier ownerEnabled,
                           BooleanSupplier phoneGranted) {
        if (!Boolean.TRUE.equals(requested)) return false;
        try {
            return ownerEnabled.getAsBoolean() && phoneGranted.getAsBoolean();
        } catch (RuntimeException unavailable) {
            return false;
        }
    }
}