package com.local.haley.agent;

import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Paint;
import android.view.View;

/**
 * A sound card's waveform: one bar per slice of the sound, the part already played in the
 * accent colour. It draws only the peaks it was given; it never reads the sound itself.
 */
final class HaleyWaveView extends View {
    private float[] peaks = new float[0];
    private float played = 0f;
    private final Paint done = new Paint(Paint.ANTI_ALIAS_FLAG), rest = new Paint(Paint.ANTI_ALIAS_FLAG);

    HaleyWaveView(Context c, int accent, int soft) {
        super(c);
        done.setColor(accent);
        rest.setColor(soft);
        setMinimumHeight(Math.round(56 * c.getResources().getDisplayMetrics().density));
        setImportantForAccessibility(IMPORTANT_FOR_ACCESSIBILITY_NO);
    }

    void peaks(float[] p) { peaks = p == null ? new float[0] : p; invalidate(); }

    /** How much has been played, 0 to 1. */
    void played(float fraction) {
        float f = Math.max(0f, Math.min(1f, fraction));
        if (Math.abs(f - played) < 0.002f) return;
        played = f;
        invalidate();
    }

    @Override protected void onMeasure(int w, int h) {
        setMeasuredDimension(getDefaultSize(getSuggestedMinimumWidth(), w), resolveSize(getSuggestedMinimumHeight(), h));
    }

    @Override protected void onDraw(Canvas canvas) {
        int n = peaks.length;
        if (n == 0) return;
        float w = getWidth(), h = getHeight(), slot = w / n, bar = Math.max(1f, slot * 0.6f), mid = h / 2f;
        for (int i = 0; i < n; i++) {
            float half = Math.max(1f, peaks[i] * (h / 2f - 2f));
            float x = i * slot + (slot - bar) / 2f;
            canvas.drawRect(x, mid - half, x + bar, mid + half, (i + 0.5f) / n <= played ? done : rest);
        }
    }
}
