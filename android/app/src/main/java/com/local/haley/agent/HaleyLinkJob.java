package com.local.haley.agent;

import android.app.KeyguardManager;
import android.app.job.JobParameters;
import android.app.job.JobService;
import android.os.Handler;
import android.os.Looper;
import io.flutter.plugin.common.MethodChannel;

/** Uses the existing background engine, without opening a voice session. */
public final class HaleyLinkJob extends JobService {
    private final Handler main = new Handler(Looper.getMainLooper());
    private JobParameters active;

    @Override public boolean onStartJob(JobParameters params) {
        if (getSystemService(KeyguardManager.class).isDeviceLocked()) return false;
        active = params;
        HaleyHeadless.start(this);
        main.post(() -> tryReady(params, 60));
        return true;
    }

    private void tryReady(JobParameters params, int remaining) {
        if (active != params) return;
        if (remaining == 0) { finish(params); return; }
        var engine = HaleyHeadless.engine();
        if (engine == null) {
            main.postDelayed(() -> tryReady(params, remaining - 1), 250);
            return;
        }
        main.postDelayed(() -> finish(params), 180000);
        new MethodChannel(engine.getDartExecutor().getBinaryMessenger(), "com.local.haley/headless_turn")
            .invokeMethod("syncDevices", null, new MethodChannel.Result() {
                public void success(Object value) { finish(params); }
                public void error(String code, String message, Object details) { finish(params); }
                public void notImplemented() { finish(params); }
            });
    }

    private void finish(JobParameters params) {
        if (active != params) return;
        active = null;
        main.removeCallbacksAndMessages(null);
        jobFinished(params, false);
    }

    @Override public boolean onStopJob(JobParameters params) {
        active = null;
        main.removeCallbacksAndMessages(null);
        return false;
    }
}
