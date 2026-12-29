package com.local.haley.agent.camera;

import com.local.haley.agent.ocr.HaleySigns;
import android.annotation.SuppressLint;
import android.app.Activity;
import android.content.ClipData;
import android.content.ClipboardManager;
import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.graphics.Path;
import android.graphics.RectF;
import android.os.Build;
import android.os.Bundle;
import android.view.Gravity;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewGroup;
import android.view.WindowManager;
import android.widget.Button;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import android.widget.TextView;


import java.io.ByteArrayOutputStream;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.function.BiConsumer;
import java.util.function.Consumer;

/**
 * The screen standing still, with a glow around it: a circle, a scribble or a tap picks a part of
 * it. Left alone for a moment after that, Haley does what was asked (or says what it is); the
 * buttons and her name do the rest. Another circle picks another part.
 */
public final class HaleyCircleActivity extends Activity {
  private static final int MAX_SIDE = 1280;
  private static final int GLOW = 0xFF5CC8FF;

  private final ExecutorService worker = Executors.newSingleThreadExecutor();
  private final List<Button> choices = new ArrayList<>();
  private Bitmap shot;
  private String launchTicket;
  private Glass glass;
  private TextView captionView;
  private View below;
  private final HaleySigns signs = new HaleySigns(this);
  private boolean busy;
  private boolean visible;

  /** Only circled: what was asked for with words before it, or what it is. */
  private final Runnable first = () -> choose("asked", "Looking at it...");

  boolean chosen() {
    return glass.region != null;
  }

  @Override
  protected void onCreate(Bundle state) {
    super.onCreate(state);
    launchTicket = getIntent().getStringExtra(HaleyCircle.LAUNCH);
    shot = HaleyCircle.unlocked(this) ? HaleyCircle.claim(launchTicket) : null;
    if (shot == null) {
      finish();
      return;
    }
    WindowManager.LayoutParams window = getWindow().getAttributes();
    window.flags |= WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON | WindowManager.LayoutParams.FLAG_SECURE;
    if (Build.VERSION.SDK_INT >= 30) window.layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS;
    getWindow().setAttributes(window);
    // Under the bars, which stay: hiding them brings up Android's own "Viewing full screen" over the picture.
    getWindow().getDecorView().setSystemUiVisibility(View.SYSTEM_UI_FLAG_LAYOUT_STABLE | View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN
        | View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION);
    getWindow().setStatusBarColor(Color.TRANSPARENT);
    getWindow().setNavigationBarColor(Color.TRANSPARENT);
    if (Build.VERSION.SDK_INT >= 29) getWindow().setNavigationBarContrastEnforced(false);

    FrameLayout root = new FrameLayout(this);
    root.setBackgroundColor(Color.BLACK);
    glass = new Glass();
    glass.setContentDescription("The screen, standing still. Circle or tap what you mean.");
    root.addView(glass, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));

    captionView = new TextView(this);
    captionView.setMaxLines(12);
    captionView.setMovementMethod(new android.text.method.ScrollingMovementMethod());
    captionView.setAccessibilityLiveRegion(View.ACCESSIBILITY_LIVE_REGION_POLITE);
    captionView.setTextColor(Color.WHITE);
    captionView.setTextSize(16);
    captionView.setPadding(dp(16), dp(8), dp(16), dp(8));
    captionView.setText("Circle or tap what you mean.");

    LinearLayout panel = new LinearLayout(this);
    panel.setOrientation(LinearLayout.VERTICAL);
    panel.setBackgroundColor(0xE6000000);
    panel.setPadding(dp(8), dp(4), dp(8), dp(24));
    panel.setOnApplyWindowInsetsListener((v, insets) -> {
      v.setPadding(dp(8), dp(4), dp(8), dp(8) + Math.max(dp(16), insets.getSystemWindowInsetBottom()));
      return insets;
    });
    panel.addView(captionView);
    LinearLayout asks = row(panel);
    button(asks, "What is this", () -> choose("describe", "Looking at it..."), true);
    button(asks, "Translate", () -> choose("translate", "Reading it to translate..."), true);
    button(asks, "Read it", () -> choose("read", "Reading the words..."), true);
    button(asks, "Look it up", () -> choose("lookup", "Looking it up..."), true);
    LinearLayout keeps = row(panel);
    button(keeps, "Copy", () -> choose("copy", "Copying the words..."), true);
    button(keeps, "Save", () -> choose("save", "Saving it..."), true);
    button(keeps, "Share", () -> choose("share", "One moment..."), true);
    button(keeps, "Close", this::finish, false);
    below = panel;
    root.addView(panel, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.BOTTOM));
    setContentView(root);
    choosing();
  }

  private LinearLayout row(LinearLayout panel) {
    LinearLayout r = new LinearLayout(this);
    panel.addView(r);
    return r;
  }

  private void button(LinearLayout row, String label, Runnable does, boolean needsPart) {
    Button b = new Button(this);
    b.setAllCaps(false);
    b.setText(label);
    b.setTextSize(13);
    b.setPadding(dp(4), 0, dp(4), 0);
    b.setMinHeight(dp(48));
    android.graphics.drawable.GradientDrawable pill = new android.graphics.drawable.GradientDrawable();
    pill.setColor(0xFF10222E);
    pill.setStroke(dp(1), GLOW);
    pill.setCornerRadius(dp(14));
    b.setBackground(new android.graphics.drawable.RippleDrawable(android.content.res.ColorStateList.valueOf(0x405CC8FF), pill, null));
    b.setStateListAnimator(null);
    b.setTextColor(Color.WHITE);
    b.setOnClickListener(v -> does.run());
    LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f);
    lp.setMargins(dp(4), dp(4), dp(4), dp(4));
    row.addView(b, lp);
    if (needsPart) choices.add(b);
  }

  private void choosing() {
    for (Button b : choices) {
      b.setEnabled(chosen() && !busy);
      b.setAlpha(b.isEnabled() ? 1f : 0.45f);
    }
  }

  private void choose(String what, String working) {
    glass.removeCallbacks(first);
    if (busy || !chosen()) return;
    busy = true;
    choosing();
    caption(working);
    final RectF about = glass.region;
    final boolean[] back = {false};
    Consumer<String> done = said -> runOnUiThread(() -> {
      if (back[0]) return;
      back[0] = true;
      busy = false;
      choosing();
      // Something else was circled meanwhile: that is what is wanted now.
      if (about != glass.region) {
        glass.postDelayed(first, 600);
        return;
      }
      caption(said == null || said.isEmpty() ? "I could not do that just now. Say \"Haley\" and ask, or tap it again." : said);
    });
    BiConsumer<String, Consumer<String>> to = HaleyCircle.picked;
    if (to == null) done.accept(null);
    else to.accept(what, done);
  }

  void caption(String text) {
    runOnUiThread(() -> {
      captionView.setText(text);
      captionView.scrollTo(0, 0);
    });
  }

  private int dp(int v) {
    return Math.round(v * getResources().getDisplayMetrics().density);
  }

  /** The part that was circled, no larger than is looked at; null before anything was. */
  private Bitmap part() {
    RectF r = glass.region;
    if (r == null || shot == null) return null;
    int x = Math.max(0, Math.round(r.left)), y = Math.max(0, Math.round(r.top));
    int w = Math.min(shot.getWidth() - x, Math.round(r.width())), h = Math.min(shot.getHeight() - y, Math.round(r.height()));
    if (w < 1 || h < 1) return null;
    Bitmap cut = Bitmap.createBitmap(shot, x, y, w, h);
    // Reading needs at least 32 points a side.
    float scale = Math.min((float) MAX_SIDE / Math.max(w, h), Math.max(1f, 64f / Math.min(w, h)));
    return scale == 1f ? cut : Bitmap.createScaledBitmap(cut, Math.max(1, Math.round(w * scale)), Math.max(1, Math.round(h * scale)), true);
  }

  private static Object nothing() {
    return HaleyLiveCamera.status("NO_PART", "Circle or tap something first.");
  }

  private static Object selectionEnded() {
    return HaleyLiveCamera.status("CHANGED", "That screen selection is no longer available.");
  }

  private boolean readable(RectF selected) {
    android.app.KeyguardManager keyguard = getSystemService(android.app.KeyguardManager.class);
    return visible && !isFinishing() && !isDestroyed() && HaleyCircle.isCurrent(this)
        && keyguard != null && !keyguard.isKeyguardLocked() && !keyguard.isDeviceLocked()
        && glass != null && selected == glass.region;
  }

  void frame(Consumer<Object> reply) {
    final RectF selected = glass == null ? null : glass.region;
    if (!readable(selected)) { reply.accept(selectionEnded()); return; }
    Bitmap cut = part();
    if (cut == null) {
      reply.accept(nothing());
      return;
    }
    worker.execute(() -> {
      ByteArrayOutputStream out = new ByteArrayOutputStream();
      cut.compress(Bitmap.CompressFormat.JPEG, 92, out);
      Map<String, Object> m = HaleyLiveCamera.status("OK", null);
      m.put("image", out.toByteArray());
      runOnUiThread(() -> reply.accept(readable(selected) ? m : selectionEnded()));
    });
  }

  void readText(Consumer<Object> reply) {
    final RectF selected = glass == null ? null : glass.region;
    if (!readable(selected)) { reply.accept(selectionEnded()); return; }
    Bitmap cut = part();
    if (cut == null) {
      reply.accept(nothing());
      return;
    }
    worker.execute(() -> {
      Map<String, Object> m;
      try {
        String words = signs.read(cut, 0).getText();
        m = HaleyLiveCamera.status("OK", null);
        m.put("text", words);
      } catch (Exception e) {
        m = HaleyLiveCamera.status("FAILED", "I could not read the words in that part.");
      }
      Map<String, Object> said = m;
      runOnUiThread(() -> reply.accept(readable(selected) ? said : selectionEnded()));
    });
  }

  void copy(Consumer<Object> reply) {
    final RectF selected = glass == null ? null : glass.region;
    readText(r -> {
      if (!readable(selected)) { reply.accept(selectionEnded()); return; }
      String text = r instanceof Map<?, ?> m && m.get("text") instanceof String s ? s.trim() : "";
      if (!text.isEmpty()) {
        ClipboardManager clip = getSystemService(ClipboardManager.class);
        try {
          if (clip == null) throw new IllegalStateException("No clipboard manager");
          clip.setPrimaryClip(ClipData.newPlainText("From the screen", text));
        } catch (RuntimeException denied) {
          reply.accept(HaleyLiveCamera.status("FAILED", "I could not copy the selected words."));
          return;
        }
      }
      reply.accept(r);
    });
  }

  @Override
  protected void onStart() {
    super.onStart();
    visible = shot != null && !isFinishing() && HaleyCircle.up(this, launchTicket);
    if (!visible) finish();
  }

  @Override
  protected void onStop() {
    visible = false;
    // Out of sight, it is over: the picture of the screen is not kept.
    if (!isChangingConfigurations()) {
      finish();
      HaleyCircle.gone(this, launchTicket); // the card comes back now, not when Android gets to onDestroy
    }
    super.onStop();
  }

  @Override
  protected void onDestroy() {
    HaleyCircle.gone(this, launchTicket);
    if (glass != null) glass.removeCallbacks(first);
    new Thread(signs::close, "haley-signs-close").start(); // waits for a reading in hand
    worker.shutdown();
    super.onDestroy();
  }

  /** The still picture, the line drawn on it and the part that was picked. */
  private final class Glass extends View {
    private final Paint line = new Paint(Paint.ANTI_ALIAS_FLAG), shade = new Paint(), picture = new Paint(Paint.FILTER_BITMAP_FLAG);
    private final Path path = new Path();
    private final RectF drawn = new RectF(), where = new RectF();
    /** In the picture's own points. */
    RectF region;
    private float scale = 1, left, top, downX, downY;

    Glass() {
      super(HaleyCircleActivity.this);
      line.setStyle(Paint.Style.STROKE);
      line.setStrokeCap(Paint.Cap.ROUND);
      line.setStrokeJoin(Paint.Join.ROUND);
      line.setColor(GLOW);
      shade.setColor(0x8C000000);
    }

    @Override
    protected void onDraw(Canvas canvas) {
      scale = Math.min((float) getWidth() / shot.getWidth(), (float) getHeight() / shot.getHeight());
      left = (getWidth() - shot.getWidth() * scale) / 2;
      top = (getHeight() - shot.getHeight() * scale) / 2;
      where.set(left, top, left + shot.getWidth() * scale, top + shot.getHeight() * scale);
      canvas.drawBitmap(shot, null, where, picture);
      if (region != null) {
        RectF r = new RectF(left + region.left * scale, top + region.top * scale, left + region.right * scale, top + region.bottom * scale);
        canvas.save();
        if (Build.VERSION.SDK_INT >= 26) canvas.clipOutRect(r);
        canvas.drawRect(0, 0, getWidth(), getHeight(), shade);
        canvas.restore();
        line.setStrokeWidth(dp(3));
        canvas.drawRoundRect(r, dp(10), dp(10), line);
      }
      line.setStrokeWidth(dp(5));
      canvas.drawPath(path, line);
      // The glow that says the screen stands still.
      for (int i = 1; i <= 4; i++) {
        line.setAlpha(255 / (i * i));
        line.setStrokeWidth(dp(3));
        float in = dp(3) * (i - 0.5f);
        canvas.drawRoundRect(in, in, getWidth() - in, getHeight() - in, dp(24), dp(24), line);
      }
      line.setAlpha(255);
    }

    @SuppressLint("ClickableViewAccessibility")
    @Override
    public boolean onTouchEvent(MotionEvent e) {
      switch (e.getActionMasked()) {
        case MotionEvent.ACTION_DOWN -> {
          removeCallbacks(first);
          downX = e.getX();
          downY = e.getY();
          path.reset();
          path.moveTo(downX, downY);
          drawn.set(downX, downY, downX, downY);
          below.animate().alpha(0.15f).setDuration(120).start(); // what is under it can be circled too
        }
        case MotionEvent.ACTION_MOVE -> {
          for (int i = 0; i < e.getHistorySize(); i++) to(e.getHistoricalX(i), e.getHistoricalY(i));
          to(e.getX(), e.getY());
        }
        case MotionEvent.ACTION_UP -> {
          below.animate().alpha(1).setDuration(120).start();
          path.reset();
          // A tap means the thing right there.
          if (Math.max(drawn.width(), drawn.height()) < dp(24)) {
            float half = Math.min(getWidth(), getHeight()) * 0.22f;
            drawn.set(downX - half, downY - half, downX + half, downY + half);
          } else {
            drawn.inset(-dp(6), -dp(6));
            // A stroke along or under a line of words means the words, not the height of the stroke.
            float flat = dp(56) - drawn.height(), thin = dp(56) - drawn.width();
            if (flat > 0) drawn.inset(0, -flat / 2);
            if (thin > 0) drawn.inset(-thin / 2, 0);
          }
          RectF r = new RectF((drawn.left - left) / scale, (drawn.top - top) / scale, (drawn.right - left) / scale, (drawn.bottom - top) / scale);
          if (r.intersect(0, 0, shot.getWidth(), shot.getHeight()) && r.width() >= 8 && r.height() >= 8) {
            region = r;
            HaleyCircle.selected(HaleyCircleActivity.this);
            choosing();
            caption("Tap what you want to know.");
            if (!busy) postDelayed(first, 1500);
          }
        }
        case MotionEvent.ACTION_CANCEL -> {
          below.animate().alpha(1).setDuration(120).start();
          path.reset();
        }
        default -> { }
      }
      invalidate();
      return true;
    }

    private void to(float x, float y) {
      path.lineTo(x, y);
      drawn.union(x, y);
    }
  }
}
