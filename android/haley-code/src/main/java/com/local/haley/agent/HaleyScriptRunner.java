package com.local.haley.agent;

import android.content.Context;

/** Public door for Pipeline Studio's Script step into the isolated QuickJS worker ({@link LocalCode}). */
public final class HaleyScriptRunner {
    private HaleyScriptRunner() {}

    /** Blocks (call off the UI thread). The script sees only {@code input}; its last value comes back as text. */
    public static String run(Context context, String script, String input) throws Exception {
        return LocalCode.eval(context, script, input);
    }
}