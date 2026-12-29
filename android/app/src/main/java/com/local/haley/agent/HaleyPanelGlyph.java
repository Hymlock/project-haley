package com.local.haley.agent;

import android.content.Context;
import android.graphics.Canvas;
import android.graphics.ColorFilter;
import android.graphics.Paint;
import android.graphics.Path;
import android.graphics.PixelFormat;
import android.graphics.RectF;
import android.graphics.Typeface;
import android.graphics.drawable.Drawable;
import android.graphics.drawable.GradientDrawable;
import android.view.View;
import android.widget.ImageView;

/**
 * The small picture buttons on the wake panel, drawn in code so the panel needs no image files:
 * plus, text (Aa), file, camera, screen search, open Haley, close, photo, video and live camera.
 */
public final class HaleyPanelGlyph extends Drawable {
    public enum Kind { PLUS, TEXT, FILE, CAMERA, SCREEN, OPEN, CLOSE, VIDEO, LIVE, SEND }

    private final Kind kind;
    private final Paint line = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint fill = new Paint(Paint.ANTI_ALIAS_FLAG);

    public HaleyPanelGlyph(Context context, Kind kind) {
        int accent = HaleyTone.accent(context);
        this.kind = kind;
        line.setStyle(Paint.Style.STROKE);
        line.setStrokeCap(Paint.Cap.ROUND);
        line.setStrokeJoin(Paint.Join.ROUND);
        line.setColor(accent);
        fill.setStyle(Paint.Style.FILL);
        fill.setColor(accent);
        fill.setTypeface(Typeface.create(Typeface.DEFAULT, Typeface.BOLD));
        fill.setTextAlign(Paint.Align.CENTER);
    }

    /** A round, touch-sized button showing one glyph, with a spoken label for screen readers. */
    public static ImageView button(Context context, Kind kind, String label, View.OnClickListener tap) {
        float dp = context.getResources().getDisplayMetrics().density;
        ImageView view = new ImageView(context);
        view.setImageDrawable(new HaleyPanelGlyph(context, kind));
        int pad = Math.round(11 * dp);
        view.setPadding(pad, pad, pad, pad);
        GradientDrawable ring = new GradientDrawable();
        ring.setShape(GradientDrawable.OVAL);
        ring.setColor(HaleyTone.accent(context, 28));
        ring.setStroke(Math.round(dp), HaleyTone.accent(context, 110));
        view.setBackground(ring);
        view.setContentDescription(label);
        view.setTooltipText(label);
        view.setClickable(true);
        view.setFocusable(true);
        view.setOnClickListener(tap);
        int size = Math.round(48 * dp);
        android.widget.LinearLayout.LayoutParams at = new android.widget.LinearLayout.LayoutParams(size, size);
        at.setMarginEnd(Math.round(10 * dp));
        view.setLayoutParams(at);
        return view;
    }

    @Override public void draw(Canvas canvas) {
        RectF b = new RectF(getBounds());
        float s = Math.min(b.width(), b.height());
        if (s <= 0) return;
        canvas.save();
        canvas.translate(b.left + (b.width() - s) / 2f, b.top + (b.height() - s) / 2f);
        line.setStrokeWidth(s * 0.085f);
        switch (kind) {
            case PLUS -> {
                canvas.drawLine(s * 0.5f, s * 0.14f, s * 0.5f, s * 0.86f, line);
                canvas.drawLine(s * 0.14f, s * 0.5f, s * 0.86f, s * 0.5f, line);
            }
            case CLOSE -> {
                canvas.drawLine(s * 0.2f, s * 0.2f, s * 0.8f, s * 0.8f, line);
                canvas.drawLine(s * 0.8f, s * 0.2f, s * 0.2f, s * 0.8f, line);
            }
            case TEXT -> {
                // A large A beside a small a: the usual sign for typing.
                fill.setTextSize(s * 0.78f);
                canvas.drawText("A", s * 0.32f, s * 0.80f, fill);
                fill.setTextSize(s * 0.52f);
                canvas.drawText("a", s * 0.78f, s * 0.80f, fill);
            }
            case FILE -> {
                // A page with a folded corner.
                Path page = new Path();
                page.moveTo(s * 0.22f, s * 0.08f);
                page.lineTo(s * 0.58f, s * 0.08f);
                page.lineTo(s * 0.80f, s * 0.30f);
                page.lineTo(s * 0.80f, s * 0.92f);
                page.lineTo(s * 0.22f, s * 0.92f);
                page.close();
                canvas.drawPath(page, line);
                Path fold = new Path();
                fold.moveTo(s * 0.58f, s * 0.08f);
                fold.lineTo(s * 0.58f, s * 0.30f);
                fold.lineTo(s * 0.80f, s * 0.30f);
                canvas.drawPath(fold, line);
                canvas.drawLine(s * 0.36f, s * 0.54f, s * 0.66f, s * 0.54f, line);
                canvas.drawLine(s * 0.36f, s * 0.72f, s * 0.66f, s * 0.72f, line);
            }
            case CAMERA -> {
                canvas.drawRoundRect(s * 0.08f, s * 0.28f, s * 0.92f, s * 0.86f, s * 0.10f, s * 0.10f, line);
                Path bump = new Path();
                bump.moveTo(s * 0.34f, s * 0.28f);
                bump.lineTo(s * 0.41f, s * 0.14f);
                bump.lineTo(s * 0.59f, s * 0.14f);
                bump.lineTo(s * 0.66f, s * 0.28f);
                canvas.drawPath(bump, line);
                canvas.drawCircle(s * 0.5f, s * 0.57f, s * 0.16f, line);
            }
            case VIDEO -> {
                canvas.drawRoundRect(s * 0.06f, s * 0.26f, s * 0.66f, s * 0.76f, s * 0.08f, s * 0.08f, line);
                Path lens = new Path();
                lens.moveTo(s * 0.66f, s * 0.44f);
                lens.lineTo(s * 0.94f, s * 0.28f);
                lens.lineTo(s * 0.94f, s * 0.74f);
                lens.lineTo(s * 0.66f, s * 0.58f);
                canvas.drawPath(lens, line);
            }
            case LIVE -> {
                // An eye: the camera stays open and Haley looks with you.
                Path eye = new Path();
                eye.moveTo(s * 0.06f, s * 0.5f);
                eye.quadTo(s * 0.5f, s * 0.08f, s * 0.94f, s * 0.5f);
                eye.quadTo(s * 0.5f, s * 0.92f, s * 0.06f, s * 0.5f);
                canvas.drawPath(eye, line);
                canvas.drawCircle(s * 0.5f, s * 0.5f, s * 0.11f, fill);
            }
            case SCREEN -> {
                // A hand-drawn circle that overshoots its start, with a point in the middle.
                canvas.drawArc(s * 0.12f, s * 0.14f, s * 0.86f, s * 0.88f, -70f, 320f, false, line);
                canvas.drawLine(s * 0.60f, s * 0.13f, s * 0.90f, s * 0.05f, line);
                canvas.drawCircle(s * 0.49f, s * 0.51f, s * 0.07f, fill);
            }
            case OPEN -> {
                // A window with an arrow leaving its corner.
                Path box = new Path();
                box.moveTo(s * 0.46f, s * 0.20f);
                box.lineTo(s * 0.14f, s * 0.20f);
                box.lineTo(s * 0.14f, s * 0.86f);
                box.lineTo(s * 0.80f, s * 0.86f);
                box.lineTo(s * 0.80f, s * 0.54f);
                canvas.drawPath(box, line);
                canvas.drawLine(s * 0.46f, s * 0.54f, s * 0.88f, s * 0.12f, line);
                Path head = new Path();
                head.moveTo(s * 0.62f, s * 0.12f);
                head.lineTo(s * 0.88f, s * 0.12f);
                head.lineTo(s * 0.88f, s * 0.38f);
                canvas.drawPath(head, line);
            }
            case SEND -> {
                Path plane = new Path();
                plane.moveTo(s * 0.10f, s * 0.14f);
                plane.lineTo(s * 0.92f, s * 0.5f);
                plane.lineTo(s * 0.10f, s * 0.86f);
                plane.lineTo(s * 0.26f, s * 0.5f);
                plane.close();
                canvas.drawPath(plane, line);
            }
        }
        canvas.restore();
    }

    @Override public void setAlpha(int alpha) { line.setAlpha(alpha); fill.setAlpha(alpha); }
    @Override public void setColorFilter(ColorFilter filter) { line.setColorFilter(filter); fill.setColorFilter(filter); }
    @Override public int getOpacity() { return PixelFormat.TRANSLUCENT; }
}
