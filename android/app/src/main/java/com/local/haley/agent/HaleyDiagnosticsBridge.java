package com.local.haley.agent;

import android.content.Context;

/** Lets code outside this package add a line to Haley's own diagnostics file. */
public final class HaleyDiagnosticsBridge {
    private HaleyDiagnosticsBridge() {}

    public static void line(Context context, String text) {
        try {
            HaleyDiagnostics.init(context.getApplicationContext());
            HaleyDiagnostics.line(text);
        } catch (RuntimeException ignored) { }
    }
}
