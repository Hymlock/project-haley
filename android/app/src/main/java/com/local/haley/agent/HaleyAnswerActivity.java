package com.local.haley.agent;

import android.app.Activity;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.view.WindowManager;

/**
 * A see-through, untouchable screen that sits behind Haley's wake panel while she answers.
 *
 * The phone kills a process that starts GPU work while none of its screens is in front (seen on
 * the RedMagic: a plain kill during the OpenCL model upload, every time). The wake panel is a
 * system assistant window and does not count. This activity does: while it is up Haley is the
 * front app, so the answer runs on the GPU at full speed. It shows only a faint blue edge glow,
 * takes no touches or focus, and closes as soon as the answer is done, or after two minutes at most.
 */
public final class HaleyAnswerActivity extends Activity {
    private static final long LIMIT_MS = 120_000;
    private static volatile HaleyAnswerActivity current;
    private static volatile long wantedUntil;
    private final Handler main = new Handler(Looper.getMainLooper());

    /** The panel is about to answer: allow the screen to stay up until {@link #release()}. */
    static void expect() { wantedUntil = SystemClock.elapsedRealtime() + LIMIT_MS; }

    /** The answer is finished or was stopped. */
    static void release() {
        wantedUntil = 0;
        HaleyAnswerActivity shown = current;
        // Still making a picture, sound or song: it closes by itself when that is done.
        // The same while a model is loading or answering: closing now would leave Haley off the
        // front in the middle of a load, which this phone kills (Dec 10, 8:24 and 8:42 PM: the
        // card closed fourteen seconds into a load and she was gone two seconds later).
        if (shown == null) return;
        if (HaleyHeadless.longJobRunning() || LocalChat.modelBusy()) shown.main.post(shown::closeWhenDue);
        else shown.runOnUiThread(shown::finish);
    }

    static boolean shown() { return current != null; }

    /** Her card's line keeps her on the screen now (HaleyAssistantSessionService): this one goes, and
     *  the keyboard and the back gesture are the owner's app's again. */
    static void drop() {
        wantedUntil = 0;
        HaleyAnswerActivity a = current;
        if (a != null) a.runOnUiThread(a::finish);
    }

    /**
     * {@link #drop()}, but never in the middle of a model's load: the line alone does not count as
     * Haley in front, and the phone closed her within a second of it (Dec 12, 10:04 PM: woken,
     * nothing said, the card closed ten seconds into the load). Looked at again every tenth of a second.
     */
    static void dropWhenLoaded() { dropWhenLoaded(SystemClock.elapsedRealtime()); }
    private static void dropWhenLoaded(long since) {
        HaleyAnswerActivity a = current;
        if (a == null || !LocalChat.warming) { drop(); return; }
        wantedUntil = 0;
        if (LOAD_LIMIT_MS < SystemClock.elapsedRealtime() - since) { drop(); return; }
        a.main.postDelayed(() -> { if (wantedUntil == 0) dropWhenLoaded(since); }, 100);
    }
    /** Longer than any load takes: one that never ends does not keep the screen up. */
    private static final long LOAD_LIMIT_MS = 60_000;

    /** The glow is Haley's, not part of the app under it: out of a screenshot, then back. */
    static void glow(boolean on) {
        HaleyAnswerActivity a = current;
        if (a != null) a.getWindow().getDecorView().setAlpha(on ? 1f : 0f);
    }


    @Override protected void onCreate(Bundle state) {
        super.onCreate(state);
        // Over the lock screen too (owner: Haley answers the wake word with the phone locked).
        // It shows nothing but the faint glow, takes no touches and does not unlock anything;
        // what she may say while locked is decided where the request is read, not here.
        if (android.os.Build.VERSION.SDK_INT >= 27) setShowWhenLocked(true);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE
                | WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE
                | WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL
                | WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        getWindow().setDimAmount(0f);
        // With the glow off the screen is fully invisible and still does its job.
        if (HaleyBackgroundWakeService.edgeGlow(this)) setContentView(new EdgeGlow(this));
        long left = wantedUntil - SystemClock.elapsedRealtime();
        if (left <= 0) { finish(); return; }
        current = this;
        main.postDelayed(this::closeWhenDue, left);
    }

    /** Closes at the limit, unless a later answer asked for more time. */
    private void closeWhenDue() {
        long left = wantedUntil - SystemClock.elapsedRealtime();
        // A picture, sound or song still holding the model slot keeps it up (at most ten minutes in all).
        if (left <= 0 && HaleyHeadless.longJobRunning() && SystemClock.elapsedRealtime() - opened < JOB_LIMIT_MS) {
            main.postDelayed(this::closeWhenDue, 5000);
            return;
        }
        // A model still loading or answering keeps it up too, looked at again every half second.
        if (left <= 0 && LocalChat.modelBusy() && SystemClock.elapsedRealtime() - opened < JOB_LIMIT_MS) {
            main.postDelayed(this::closeWhenDue, 500);
            return;
        }
        if (left <= 0) finish(); else main.postDelayed(this::closeWhenDue, left);
    }
    private static final long JOB_LIMIT_MS = 600_000;
    private final long opened = SystemClock.elapsedRealtime();

    /**
     * A very light glow in Haley's colour around the screen edge that breathes while she works. It
     * asks for frames only while it can be seen, and is a steady glow when the phone's animations are off.
     */
    static final class EdgeGlow extends android.view.View {
        private final android.graphics.Paint paint = new android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG);
        private final long born = SystemClock.uptimeMillis();
        private final int tone;
        EdgeGlow(android.content.Context context) {
            super(context);
            paint.setStyle(android.graphics.Paint.Style.STROKE);
            tone = HaleyTone.accent(context) & 0xFFFFFF;
        }
        /** Seen again after the card hid it (alpha alone draws nothing anew): it breathes again. */
        @Override public void setAlpha(float alpha) { super.setAlpha(alpha); invalidate(); }
        @Override protected void onDraw(android.graphics.Canvas canvas) {
            float dp = getResources().getDisplayMetrics().density;
            boolean moves = android.animation.ValueAnimator.areAnimatorsEnabled() && getAlpha() > 0;
            double phase = (SystemClock.uptimeMillis() - born) / 1800.0 * 2 * Math.PI;
            float breath = moves ? (float) (0.5 - 0.5 * Math.cos(phase)) : .6f; // 0..1, starts dark
            // Five soft rings from the edge inward; the outer ones are the brightest.
            for (int ring = 0; ring < 5; ring++) {
                float width = (2 + ring * 3) * dp;
                int alpha = Math.round((18 + 46 * breath) * (5 - ring) / 5f);
                paint.setStrokeWidth(width);
                paint.setColor(alpha << 24 | tone);
                float inset = width / 2f;
                canvas.drawRoundRect(inset, inset, getWidth() - inset, getHeight() - inset,
                        28 * dp, 28 * dp, paint);
            }
            if (moves) postInvalidateOnAnimation();
        }
    }

    @Override protected void onDestroy() {
        main.removeCallbacksAndMessages(null);
        if (current == this) current = null;
        super.onDestroy();
    }
}
