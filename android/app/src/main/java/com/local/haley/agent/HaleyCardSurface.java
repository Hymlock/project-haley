package com.local.haley.agent;

import android.content.Context;
import android.view.MotionEvent;
import android.widget.FrameLayout;

import io.flutter.embedding.android.FlutterTextureView;
import io.flutter.embedding.android.FlutterView;
import io.flutter.embedding.engine.FlutterEngine;

/**
 * Haley's own card layer (lib/widgets/haley_card_host.dart, the same work table as inside the
 * app) drawn see-through over the wake panel and the app below it, from the background engine
 * (HaleyHeadless). Only the areas the layer reports (its cards, or the whole surface while a
 * menu or the full-screen viewer is open) take touches; every other touch goes on to the
 * panel and the app underneath.
 */
final class HaleyCardSurface extends FrameLayout {
    private FlutterView view;
    private FlutterEngine attached;
    private volatile float[] areas = new float[0];
    private boolean ours;
    /** Which attach the touch areas belong to; late reports from an earlier one are dropped. */
    private int generation;
    /** Gets the layer's cards back to front (HaleyCardFocus keys) after each change and on reattach. */
    java.util.function.Consumer<java.util.List<String>> onOrder;
    Runnable onVisibilityChanged;
    private final Runnable letGo = () -> { detach(); if (onVisibilityChanged != null) onVisibilityChanged.run(); };
    private io.flutter.plugin.common.MethodChannel order;

    HaleyCardSurface(Context context) {
        super(context);
        fresh();
        setClipChildren(false);
    }

    /**
     * A new Flutter view in place of the one there. One whose engine went away first can stop
     * half-way through letting go, and then crashes Haley at its next attach (owner's phone, Dec 12).
     */
    private void fresh() {
        if (view != null) removeView(view);
        FlutterTextureView texture = new FlutterTextureView(getContext());
        texture.setOpaque(false);
        view = new FlutterView(getContext(), texture);
        addView(view, new LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT));
    }

    /** Joins the background engine's card layer. False when the engine is not running. */
    boolean attach() {
        FlutterEngine engine = HaleyHeadless.engine();
        if (engine == null) return false;
        if (attached == engine) return true;
        detach();
        try { view.attachToFlutterEngine(engine); }
        catch (RuntimeException halfWay) {
            HaleyDiagnostics.line("card layer view renewed at attach: " + halfWay.getClass().getSimpleName());
            fresh();
            try { view.attachToFlutterEngine(engine); }
            catch (RuntimeException again) {
                HaleyDiagnostics.line("card layer could not attach: " + again.getClass().getSimpleName());
                fresh();
                return false;
            }
        }
        engine.getLifecycleChannel().appIsResumed();
        attached = engine;
        HaleyHeadless.cardLetGo = letGo;
        final int mine = ++generation;
        HaleyHeadless.onCardAreas = a -> post(() -> {
            if (mine != generation) return;
            boolean wasShowing = showing(), covered = covering();
            areas = a;
            invalidate();
            if ((wasShowing != showing() || covered != covering()) && onVisibilityChanged != null) onVisibilityChanged.run();
        });
        // The layer's card order, for the one order the panel shares with it.
        order = new io.flutter.plugin.common.MethodChannel(engine.getDartExecutor().getBinaryMessenger(), "haley/card_focus");
        order.setMethodCallHandler((call, result) -> {
            if (!"order".equals(call.method) || !(call.arguments instanceof java.util.List)) { result.notImplemented(); return; }
            java.util.List<String> keys = new java.util.ArrayList<>();
            for (Object id : (java.util.List<?>) call.arguments)
                if (id instanceof Number) keys.add(HaleyCardFocus.layerKey(((Number) id).intValue()));
            post(() -> { java.util.function.Consumer<java.util.List<String>> to = onOrder; if (mine == generation && to != null) to.accept(keys); });
            result.success(null);
        });
        // A new surface starts with no touch areas: the layer sends its current ones again.
        HaleyHeadless.cardReplay();
        return true;
    }

    void detach() {
        if (attached == null) return;
        // A newer panel may hold the engine's card layer by now.
        if (HaleyHeadless.cardLetGo == letGo) {
            HaleyHeadless.cardLetGo = null;
            HaleyHeadless.onCardAreas = null;
            if (order != null) order.setMethodCallHandler(null);
        }
        order = null;
        generation++;
        try { view.detachFromFlutterEngine(); } 
        catch (RuntimeException gone) {
            HaleyDiagnostics.line("card layer view renewed at detach: " + gone.getClass().getSimpleName());
            fresh();
        }
        attached = null;
        areas = new float[0];
    }

    /** True while the layer shows anything (a card, a menu, the viewer). */
    boolean showing() { return attached != null && areas.length >= 4; }

    /** True while something it opened (a full-screen picture, a file, a menu) covers everything. */
    boolean covering() {
        float[] a = areas;
        return attached != null && a.length == 4 && a[0] <= 1 && a[1] <= 1 && getWidth() > 0
                && a[2] >= getWidth() - 2 && a[3] >= getHeight() - 2;
    }

    private boolean inside(float x, float y) {
        float[] a = areas;
        for (int i = 0; i + 3 < a.length; i += 4)
            if (x >= a[i] && x <= a[i + 2] && y >= a[i + 1] && y <= a[i + 3]) return true;
        return false;
    }

    @Override public boolean dispatchTouchEvent(MotionEvent e) {
        if (e.getActionMasked() == MotionEvent.ACTION_DOWN) ours = attached != null && inside(e.getX(), e.getY());
        if (!ours) return false; // not on a card: the panel and the app below get it
        boolean took = super.dispatchTouchEvent(e);
        if (e.getActionMasked() == MotionEvent.ACTION_UP || e.getActionMasked() == MotionEvent.ACTION_CANCEL) ours = false;
        return took || true;
    }
}
