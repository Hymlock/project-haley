package com.local.haley.agent;

import android.content.Context;
import java.io.File;
import java.io.FileWriter;
import java.io.IOException;
import java.nio.charset.StandardCharsets;

/**
 * A private, numbers-only diagnostics file for on-device testing: which model answered, threads,
 * timings, and the engine's GPU/CPU placement messages. Never prompt, reply or document text.
 * Lives at files/diagnostics/haley-diag.log in Haley's own storage; rotated at 1 MB.
 */
final class HaleyDiagnostics {
    private static final long LIMIT = 1024L * 1024;
    private static volatile File file;
    /** Debug builds keep the owner's words in log lines for testing; other builds never do. */
    private static volatile boolean words;

    private HaleyDiagnostics() {}

    static synchronized void init(Context context) {
        if (file != null) return;
        words = (context.getApplicationInfo().flags & android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE) != 0;
        File dir = new File(context.getFilesDir(), "diagnostics");
        if (!dir.isDirectory() && !dir.mkdirs()) return;
        File log = new File(dir, "haley-diag.log");
        if (log.length() > LIMIT) log.renameTo(new File(dir, "haley-diag.old.log"));
        file = log;
        if (words) watchMain();
        try {
            LocalChat.setDiagnostics(log.getAbsolutePath().getBytes(StandardCharsets.UTF_8));
        } catch (UnsatisfiedLinkError olderEngine) {
            // Engine messages are unavailable; Java lines are still written.
        }
    }

    /** Test builds only: when the screen thread is held up for over two seconds, writes where (code names, no words). */
    private static void watchMain() {
        final android.os.Handler main = new android.os.Handler(android.os.Looper.getMainLooper());
        final Thread screen = android.os.Looper.getMainLooper().getThread();
        Thread watch = new Thread(() -> {
            final java.util.concurrent.atomic.AtomicLong answered = new java.util.concurrent.atomic.AtomicLong();
            while (true) {
                final long asked = android.os.SystemClock.uptimeMillis();
                main.post(() -> answered.set(android.os.SystemClock.uptimeMillis()));
                boolean told = false;
                do {
                    android.os.SystemClock.sleep(1000);
                    if (!told && answered.get() < asked && android.os.SystemClock.uptimeMillis() - asked > 2000) {
                        told = true;
                        StringBuilder at = new StringBuilder("screen thread held");
                        StackTraceElement[] stack = screen.getStackTrace();
                        for (int i = 0; i < Math.min(stack.length, 18); i++)
                            at.append(" < ").append(stack[i].getClassName().replaceAll(".*\\.", "")).append('.').append(stack[i].getMethodName()).append(':').append(stack[i].getLineNumber());
                        line(at.toString());
                    }
                } while (answered.get() < asked);
                if (told) line("screen thread back after ms=" + (answered.get() - asked));
            }
        }, "haley-main-watch");
        watch.setDaemon(true);
        watch.start();
    }

    static synchronized void line(String text) {
        File log = file;
        if (log == null) return;
        try (FileWriter out = new FileWriter(log, true)) {
            out.write(System.currentTimeMillis() / 1000 + " app " + shown(text) +"\n");
        } catch (IOException ignored) {
            // Diagnostics never break an answer.
        }
    }

    /**
     * The line as it may be kept: in a release build, anything in brackets or quotes and anything
     * after the first ": " is dropped, because that is where request and reply words go.
     */
    static String shown(String text) {
        if (words || text == null) return text;
        String out = text.replaceAll("\\[[^\\]]*\\]", "[..]").replaceAll("\"[^\"]*\"", "\"..\"");
        int colon = out.indexOf(": ");
        return colon < 0 ? out : out.substring(0, colon + 1) + " ..";
    }
}
