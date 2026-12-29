package com.local.haley.agent;

import android.animation.ValueAnimator;
import android.app.PendingIntent;
import android.app.Service;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.content.pm.ServiceInfo;
import android.content.res.Configuration;
import android.graphics.Color;
import android.graphics.PixelFormat;
import android.graphics.Rect;
import android.graphics.drawable.GradientDrawable;
import android.graphics.drawable.RippleDrawable;
import android.os.Build;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;
import android.provider.Settings;
import android.view.Gravity;
import android.view.HapticFeedbackConstants;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewConfiguration;
import android.view.WindowInsets;
import android.view.WindowManager;
import android.view.accessibility.AccessibilityNodeInfo;
import android.view.animation.DecelerateInterpolator;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import android.widget.TextView;

import com.privateagent.private_agent.R;

import java.util.Collections;

import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodChannel;

/**
 * The floating Haley bubble: her symbol over other apps (owner, Dec 13: a complete overhaul that
 * "works correctly everywhere").
 *
 * It answers nothing itself. A tap opens the same card her name opens; holding it offers typing,
 * this screen, stop and hide, and each of those runs on the card like anything said there. It is
 * a plain Android view in Haley's own process, so it works whether or not her screen is open, and
 * comes back after a restart, an update, or Android closing her. It steps aside while her card or
 * her own screen is up.
 */
public final class HaleyBubble extends Service {
    private static final String PREFS = "haley_bubble", HIDE = "com.local.haley.BUBBLE_HIDE";
    private static final int SIZE = 56, HOLDS = 72;
    private static final Handler MAIN = new Handler(Looper.getMainLooper());
    private static volatile HaleyBubble current;
    /** The screen's engine: "stop" goes to it, because that work is its own. */
    private static MethodChannel screen;
    private static volatile boolean working;

    private WindowManager wm;
    private Bubble bubble;
    private WindowManager.LayoutParams at;
    private View menu, bin;
    private ValueAnimator glide;

    // ------------------------------------------------------------- on and off

    static SharedPreferences prefs(Context c) { return c.getSharedPreferences(PREFS, MODE_PRIVATE); }
    static boolean wanted(Context c) { return prefs(c).getBoolean("on", false); }
    static boolean allowed(Context c) { return Settings.canDrawOverlays(c); }
    /** Switched on and alive; it may be standing aside for her card or her own screen. */
    static boolean up() { return current != null; }
    static Service service() { return current; }
    static PendingIntent hideTap(Context c) {
        return PendingIntent.getService(c, 1, new Intent(c, HaleyBubble.class).setAction(HIDE), PendingIntent.FLAG_IMMUTABLE);
    }

    static boolean set(Context c, boolean on) {
        Context app = c.getApplicationContext();
        if (on && !allowed(app)) return false;
        prefs(app).edit().putBoolean("on", on).apply();
        if (!on) {
            app.stopService(new Intent(app, HaleyBubble.class));
            return true;
        }
        return start(app);
    }

    private static boolean start(Context app) {
        try {
            app.startForegroundService(new Intent(app, HaleyBubble.class));
            return true;
        } catch (RuntimeException notNow) { return false; } // Android refused a start from the background
    }

    /** Back on after a restart, an update, or her screen opening, when it was left on. */
    static void again(Context c) {
        Context app = c.getApplicationContext();
        if (current == null && wanted(app) && allowed(app)) start(app);
    }

    /** Her card or her own screen came or went. */
    static void look() {
        MAIN.removeCallbacks(LOOK);
        MAIN.postDelayed(LOOK, 120);
    }
    private static final Runnable LOOK = () -> { HaleyBubble b = current; if (b != null) b.place(); };

    static void working(boolean on) {
        if (working == on) return;
        working = on;
        MAIN.post(() -> { HaleyBubble b = current; if (b != null && b.bubble != null) b.bubble.busy(on); });
    }

    /** Her screen closed, and what it was doing with it: nothing is left to stop there. */
    public static void screenGone() {
        working(false);
    }

    public static final class Again extends BroadcastReceiver {
        @Override public void onReceive(Context c, Intent i) { again(c); HaleyAirGestures.again(c); }
    }

    public static void register(Context context, BinaryMessenger messenger, boolean isScreen) {
        Context app = context.getApplicationContext();
        MethodChannel channel = new MethodChannel(messenger, "haley/bubble");
        if (isScreen) {
            screen = channel;
            working(false); // a new screen: what the last one was doing ended with it
            again(app);
        }
        channel.setMethodCallHandler((call, result) -> {
            switch (call.method) {
                case "isOn" -> result.success(up());
                // Her card is up or a conversation has the microphone: nothing speaks over it.
                case "cardUp" -> result.success(HaleyAssistantSessionService.windowUp() || HaleyMicLease.busy());
                case "allowed" -> result.success(allowed(app));
                case "show" -> result.success(set(app, true));
                case "hide" -> result.success(set(app, false));
                case "working" -> { working(Boolean.TRUE.equals(call.arguments)); result.success(null); }
                default -> result.notImplemented();
            }
        });
    }

    // ------------------------------------------------------------- the service

    @Override public IBinder onBind(Intent i) { return null; }

    @Override public void onCreate() {
        super.onCreate();
        current = this; // Haley's one notice says so from its first showing
        if (Build.VERSION.SDK_INT >= 34) startForeground(HaleyBackgroundWakeService.NOTICE, HaleySentry.notice(this), ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE);
        else startForeground(HaleyBackgroundWakeService.NOTICE, HaleySentry.notice(this));
        wm = getSystemService(WindowManager.class);
    }

    // Android may start this again by itself, with no intent at all.
    @Override public int onStartCommand(Intent intent, int flags, int id) {
        if (intent != null && HIDE.equals(intent.getAction())) prefs(this).edit().putBoolean("on", false).apply();
        if (!wanted(this) || !allowed(this)) {
            stopSelf();
            return START_NOT_STICKY;
        }
        place();
        return START_STICKY;
    }

    @Override public void onDestroy() {
        if (current == this) current = null;
        closeMenu();
        showBin(false);
        drop();
        HaleySentry.keepNotice();
        super.onDestroy();
    }

    @Override public void onConfigurationChanged(Configuration c) {
        super.onConfigurationChanged(c);
        closeMenu();
        showBin(false);
        if (bubble == null) return;
        rest(); // turned or folded: the same side, the same share of the height
        move(at.x, at.y);
    }

    /** On the screen, unless her card or her own screen is. */
    private void place() {
        boolean aside = HaleyFront.ownScreenInFront() || HaleyAssistantSessionService.windowUp();
        if (aside) {
            closeMenu();
            showBin(false);
            drop();
            return;
        }
        if (bubble != null) return;
        bubble = new Bubble(this);
        at = params(dp(HOLDS), dp(HOLDS), WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE);
        rest();
        try {
            wm.addView(bubble, at);
            bubble.busy(working);
        } catch (RuntimeException refused) { // "Display over other apps" was just taken away
            bubble = null;
            stopSelf();
        }
    }

    private void drop() {
        if (glide != null) glide.cancel();
        if (bubble == null) return;
        bubble.busy(false);
        remove(bubble);
        bubble = null;
    }

    private void remove(View v) { try { wm.removeView(v); } catch (RuntimeException gone) { } }

    private static WindowManager.LayoutParams params(int w, int h, int flags) {
        WindowManager.LayoutParams p = new WindowManager.LayoutParams(w, h, WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
                flags | WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN | WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS, PixelFormat.TRANSLUCENT);
        p.gravity = Gravity.TOP | Gravity.LEFT;
        p.setTitle("Haley bubble");
        return p;
    }

    private int dp(float v) { return Math.round(v * getResources().getDisplayMetrics().density); }

    /** Where it may stand: clear of the status bar, the navigation bar and a camera hole. */
    private Rect room() {
        if (Build.VERSION.SDK_INT >= 30) {
            var m = getSystemService(WindowManager.class).getMaximumWindowMetrics();
            var in = m.getWindowInsets().getInsetsIgnoringVisibility(WindowInsets.Type.systemBars() | WindowInsets.Type.displayCutout());
            Rect b = m.getBounds();
            return new Rect(b.left + in.left, b.top + in.top, b.right - in.right, b.bottom - in.bottom);
        }
        android.graphics.Point p = new android.graphics.Point();
        wm.getDefaultDisplay().getRealSize(p);
        return new Rect(0, dp(28), p.x, p.y - dp(48));
    }

    private void rest() {
        Rect r = room();
        SharedPreferences p = prefs(this);
        at.x = p.getBoolean("left", false) ? r.left : r.right - at.width;
        at.y = r.top + Math.round((r.height() - at.height) * Math.max(0, Math.min(1, p.getFloat("height", 0.4f))));
    }

    private void move(int x, int y) {
        if (bubble == null) return;
        at.x = x;
        at.y = y;
        try { wm.updateViewLayout(bubble, at); } catch (RuntimeException gone) { }
    }

    /** Let go: it glides to the nearer side and stays there the next time too. */
    private void settle() {
        Rect r = room();
        int fromX = at.x, fromY = at.y;
        prefs(this).edit().putBoolean("left", at.x + at.width / 2 < r.centerX())
                .putFloat("height", (at.y - r.top) / (float) Math.max(1, r.height() - at.height)).apply();
        rest();
        int toX = at.x, toY = at.y;
        at.x = fromX;
        at.y = fromY;
        glide = ValueAnimator.ofFloat(0, 1).setDuration(HaleyTone.MOTION_MS);
        glide.setInterpolator(new DecelerateInterpolator(2));
        glide.addUpdateListener(a -> {
            float f = (float) a.getAnimatedValue();
            move(Math.round(fromX + (toX - fromX) * f), Math.round(fromY + (toY - fromY) * f));
        });
        glide.start();
    }

    // ------------------------------------------------------------- what it does

    /** Her card, as her name opens it; her own screen when she is not the phone's assistant. */
    private void talk() {
        if (HaleyAssistantService.showWakeSession(this) || HaleyAssistantService.showTypedSession(this)) return;
        openHaley();
    }

    private void openHaley() {
        Intent open = HaleyScreen.intent(this);
        if (open != null) startActivity(open);
    }

    /** Run on her card like typed words. */
    private void ask(String words) {
        if (HaleyAssistantService.ready()) HaleyAssistantSessionService.inputDone(this, words, 0, null);
        else openHaley();
    }

    private void type() {
        if (!HaleyAssistantService.ready()) { openHaley(); return; }
        startActivity(new Intent().setClassName(this, "com.privateagent.private_agent.HaleyPanelInputActivity")
                .putExtra("mode", "text").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
    }

    private void stopWork() {
        if (working && screen != null) screen.invokeMethod("stop", null);
        else ask("stop");
    }

    private void showMenu() {
        if (menu != null || bubble == null) return;
        HaleyPalette look = HaleyTone.look(this);
        int ink = look.ink;
        LinearLayout list = new LinearLayout(this);
        list.setOrientation(LinearLayout.VERTICAL);
        list.setPadding(dp(6), dp(6), dp(6), dp(6));
        GradientDrawable back = new GradientDrawable();
        back.setColor(look.surface);
        back.setCornerRadius(dp(HaleyTone.RADIUS));
        back.setStroke(dp(1), look.outline);
        list.setBackground(back);
        list.setElevation(dp(10));
        row(list, ink, "Talk to Haley", this::talk);
        row(list, ink, "Type to Haley", this::type);
        row(list, ink, "Summarize this screen", () -> ask("summarize this screen"));
        row(list, ink, "Circle to search", () -> ask("circle to search"));
        if (working || HaleyHeadless.jobRunning()) row(list, ink, "Stop what she is doing", this::stopWork);
        row(list, ink, "Open Haley", this::openHaley);
        row(list, ink, "Hide the bubble", () -> set(this, false));

        FrameLayout all = new FrameLayout(this) {
            @Override public boolean dispatchKeyEvent(android.view.KeyEvent e) {
                if (e.getKeyCode() == android.view.KeyEvent.KEYCODE_BACK && e.getAction() == android.view.KeyEvent.ACTION_UP) { closeMenu(); return true; }
                return super.dispatchKeyEvent(e);
            }
        };
        all.setOnClickListener(v -> closeMenu());
        all.setContentDescription("Close");
        Rect r = room();
        list.measure(View.MeasureSpec.makeMeasureSpec(Math.min(dp(280), r.width() - dp(24)), View.MeasureSpec.AT_MOST), View.MeasureSpec.UNSPECIFIED);
        boolean left = at.x + at.width / 2 < r.centerX();
        FrameLayout.LayoutParams p = new FrameLayout.LayoutParams(list.getMeasuredWidth(), FrameLayout.LayoutParams.WRAP_CONTENT, Gravity.TOP | Gravity.LEFT);
        p.leftMargin = left ? at.x + at.width : at.x - list.getMeasuredWidth();
        p.leftMargin = Math.max(r.left + dp(8), Math.min(p.leftMargin, r.right - dp(8) - list.getMeasuredWidth()));
        p.topMargin = Math.max(r.top + dp(8), Math.min(at.y, r.bottom - dp(8) - list.getMeasuredHeight()));
        // A short window (landscape) scrolls rather than losing its last rows.
        android.widget.ScrollView scroll = new android.widget.ScrollView(this);
        scroll.setClipToPadding(false);
        scroll.addView(list);
        all.addView(scroll, p);
        menu = all;
        try { wm.addView(all, params(WindowManager.LayoutParams.MATCH_PARENT, WindowManager.LayoutParams.MATCH_PARENT, 0)); }
        catch (RuntimeException refused) { menu = null; return; }
        scroll.setAlpha(0);
        scroll.setScaleX(0.94f);
        scroll.setScaleY(0.94f);
        scroll.setPivotX(left ? 0 : list.getMeasuredWidth());
        scroll.animate().alpha(1).scaleX(1).scaleY(1).setDuration(140).start();
    }

    private void row(LinearLayout list, int ink, String words, Runnable does) {
        TextView t = new TextView(this);
        t.setText(words);
        t.setTextColor(ink);
        t.setTextSize(HaleyTone.TITLE);
        t.setGravity(Gravity.CENTER_VERTICAL);
        t.setMinHeight(dp(HaleyTone.TOUCH));
        t.setPadding(dp(HaleyTone.GUTTER), dp(8), dp(20), dp(8));
        GradientDrawable shape = new GradientDrawable();
        shape.setColor(Color.WHITE);
        shape.setCornerRadius(dp(HaleyTone.RADIUS));
        t.setBackground(new RippleDrawable(android.content.res.ColorStateList.valueOf((ink & 0xFFFFFF) | 0x22000000), null, shape));
        t.setOnClickListener(v -> {
            closeMenu();
            // The menu is off the screen before anything reads the screen.
            MAIN.postDelayed(does, 80);
        });
        list.addView(t, new LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT));
    }

    private void closeMenu() {
        View m = menu;
        menu = null;
        if (m != null) remove(m);
    }

    /** The place to let go of it: shown only while it is dragged. */
    private void showBin(boolean on) {
        if (!on) {
            View b = bin;
            bin = null;
            if (b != null) remove(b);
            return;
        }
        if (bin != null) return;
        TextView t = new TextView(this);
        t.setText("✕  Hide");
        t.setTextColor(HaleyPalette.GLASS.ink);
        t.setTextSize(HaleyTone.LABEL);
        t.setGravity(Gravity.CENTER);
        GradientDrawable back = new GradientDrawable();
        back.setColor(HaleyPalette.GLASS.surface);
        back.setStroke(dp(1), HaleyPalette.GLASS.outline);
        back.setCornerRadius(dp(28));
        t.setBackground(back);
        Rect r = room();
        // Wider and taller with the phone's larger text, never cut.
        t.measure(View.MeasureSpec.UNSPECIFIED, View.MeasureSpec.UNSPECIFIED);
        WindowManager.LayoutParams p = params(Math.min(r.width(), Math.max(dp(132), t.getMeasuredWidth() + dp(2 * HaleyTone.GUTTER))),
                Math.max(dp(56), t.getMeasuredHeight() + dp(HaleyTone.GUTTER)), WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE | WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE);
        p.x = r.centerX() - p.width / 2;
        p.y = r.bottom - p.height - dp(24);
        try { wm.addView(t, p); bin = t; } catch (RuntimeException refused) { }
    }

    private boolean overBin() {
        Rect r = room();
        int cx = at.x + at.width / 2, cy = at.y + at.height / 2;
        return bin != null && Math.abs(cx - r.centerX()) < dp(96) && cy > r.bottom - dp(112);
    }

    /** Her sphere itself: it moves only while she works and is completely still at rest, so it costs nothing over a game. */
    private final class Bubble extends HaleyOrb {
        private final int slop = ViewConfiguration.get(getContext()).getScaledTouchSlop();
        private float downX, downY;
        private int startX, startY;
        private boolean dragging, held, busy;
        private final Runnable hold = () -> { held = true; performLongClick(); };
        private final Runnable fade = () -> { if (!busy) { live(false); animate().alpha(0.72f).setDuration(500).start(); } };

        Bubble(Context c) {
            super(c);
            setImportantForAccessibility(IMPORTANT_FOR_ACCESSIBILITY_YES);
            setContentDescription("Haley");
            // Not announced by itself: "Haley" said aloud would wake her.
            setClickable(true);
            setLongClickable(true);
            setOnClickListener(v -> talk());
            setOnLongClickListener(v -> { performHapticFeedback(HapticFeedbackConstants.LONG_PRESS); showMenu(); return true; });
            live(true);
            postDelayed(fade, 4000);
        }

        void busy(boolean on) {
            setContentDescription(on ? "Haley, working" : "Haley");
            if (on == busy) return;
            busy = on;
            show(on ? HaleyOrbState.WORKING : HaleyOrbState.IDLE);
            awake();
            if (!on) postDelayed(fade, 2000);
        }

        private void awake() {
            removeCallbacks(fade);
            animate().cancel();
            setAlpha(1);
            live(true);
        }

        @Override protected void onLayout(boolean changed, int l, int t, int r, int b) {
            super.onLayout(changed, l, t, r, b);
            // Dragging it from the edge is not the "back" gesture.
            if (Build.VERSION.SDK_INT >= 29) setSystemGestureExclusionRects(Collections.singletonList(new Rect(0, 0, r - l, b - t)));
        }

        @Override public boolean onTouchEvent(MotionEvent e) {
            switch (e.getActionMasked()) {
                case MotionEvent.ACTION_DOWN -> {
                    if (glide != null) glide.cancel();
                    awake();
                    dragging = held = false;
                    downX = e.getRawX();
                    downY = e.getRawY();
                    startX = at.x;
                    startY = at.y;
                    animate().scaleX(0.92f).scaleY(0.92f).setDuration(90).start();
                    postDelayed(hold, ViewConfiguration.getLongPressTimeout());
                }
                case MotionEvent.ACTION_MOVE -> {
                    float dx = e.getRawX() - downX, dy = e.getRawY() - downY;
                    if (!dragging && !held && Math.hypot(dx, dy) > slop) {
                        dragging = true;
                        removeCallbacks(hold);
                        showBin(true);
                    }
                    if (dragging) {
                        boolean was = overBin();
                        move(Math.round(startX + dx), Math.round(startY + dy));
                        if (bin != null && overBin() != was) {
                            performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK);
                            bin.animate().scaleX(was ? 1 : 1.12f).scaleY(was ? 1 : 1.12f).setDuration(100).start();
                        }
                    }
                }
                case MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                    removeCallbacks(hold);
                    animate().scaleX(1).scaleY(1).setDuration(120).start();
                    postDelayed(fade, 4000);
                    if (dragging) {
                        boolean away = overBin() && e.getActionMasked() == MotionEvent.ACTION_UP;
                        showBin(false);
                        if (away) set(HaleyBubble.this, false); else settle();
                    } else if (!held && e.getActionMasked() == MotionEvent.ACTION_UP) performClick();
                }
                default -> { }
            }
            return true;
        }

        @Override public void onInitializeAccessibilityNodeInfo(AccessibilityNodeInfo info) {
            super.onInitializeAccessibilityNodeInfo(info);
            info.setClassName("android.widget.Button");
            info.addAction(new AccessibilityNodeInfo.AccessibilityAction(AccessibilityNodeInfo.ACTION_CLICK, "talk"));
            info.addAction(new AccessibilityNodeInfo.AccessibilityAction(AccessibilityNodeInfo.ACTION_LONG_CLICK, "more choices"));
        }

        @Override protected void onDetachedFromWindow() {
            removeCallbacks(hold);
            removeCallbacks(fade);
            super.onDetachedFromWindow();
        }
    }
}
