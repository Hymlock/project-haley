package com.local.haley.agent;

import android.animation.ValueAnimator;
import android.content.Context;
import android.graphics.BlurMaskFilter;
import android.graphics.Canvas;
import android.graphics.LinearGradient;
import android.graphics.Paint;
import android.graphics.Path;
import android.graphics.RadialGradient;
import android.graphics.RuntimeShader;
import android.graphics.Shader;
import android.os.Build;
import android.view.View;

import androidx.annotation.RequiresApi;

/**
 * Haley's living sphere outside her app: on the floating bubble and on the wake card. From Android
 * 13 it is drawn by the same shader as the one on her main screen (shaders/haley.frag, kept the
 * same by test/haley_orb_parity_test.dart); before that by plain shapes in the same colours.
 *
 * Owner, Dec 13: it moves to show that she is working (HaleyOrbState.moves: listening, thinking,
 * working, speaking) and is completely still at every other time. Still means no frame is asked
 * for at all. The same when it is not [live], not on the screen, behind a dark screen, or when the
 * phone's animations are off: then the states differ by colour only.
 */
public class HaleyOrb extends View {
    private static final float[] RING = {162.40f,83.44f,152.48f,75.01f,137.62f,68.22f,119.33f,68.21f,85.09f,68.14f,59.93f,95.50f,58.53f,125.68f,
            57.43f,161.24f,90.72f,192.19f,123.97f,192.02f,158.56f,191.07f,184.44f,163.19f,183.98f,130.51f,183.53f,118.47f,180.32f,108.81f,176.22f,101.34f,
            175.42f,100.79f,178.18f,110.97f,178.08f,114.14f,177.66f,142.85f,154.33f,167.98f,125.27f,169.37f,95.93f,169.38f,71.95f,146.53f,72.05f,125.46f,
            72.70f,103.10f,98.63f,76.94f,134.34f,75.50f,144.88f,75.93f,157.15f,79.02f,162.40f,83.44f};
    private static final float[] STAR = {170.84f,65.56f,173.71f,76.31f,176.67f,85.22f,194.27f,87.51f,180.25f,89.48f,173.84f,95.94f,171.55f,108.09f,
            168.88f,96.53f,162.37f,90.36f,146.90f,88.11f,160.50f,86.66f,168.51f,79.54f,170.84f,65.56f};

    private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG), mark = new Paint(Paint.ANTI_ALIAS_FLAG), halo = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Path ring = path(RING), star = path(STAR);
    private final BlurMaskFilter soft = new BlurMaskFilter(7, BlurMaskFilter.Blur.NORMAL);
    private final Glass glass = Build.VERSION.SDK_INT >= 33 ? Glass.make() : null;
    private int accent, tone, from;
    private HaleyOrbState state = HaleyOrbState.IDLE;
    private float clock, speed = 1, fromSpeed = 1, change = 1;
    private long last;
    private Shader metal, glow, body; // made again only for another colour or size
    private int metalTone, plainTone;
    private float plainSide;
    private final float[] bands = new float[3];
    private boolean live, told;
    private final Runnable step = this::step;

    public HaleyOrb(Context c) {
        super(c);
        accent = HaleyTone.accent(c);
        tone = from = state.tone(accent);
        setImportantForAccessibility(IMPORTANT_FOR_ACCESSIBILITY_NO);
    }

    private static Path path(float[] n) {
        Path p = new Path();
        p.moveTo(n[0], n[1]);
        for (int i = 2; i + 5 < n.length; i += 6) p.cubicTo(n[i], n[i + 1], n[i + 2], n[i + 3], n[i + 4], n[i + 5]);
        p.close();
        return p;
    }

    public void show(HaleyOrbState now) {
        if (now == state) return;
        from = tone;
        fromSpeed = speed;
        change = 0;
        state = now;
        if (told) {
            // Never announced while she hears or is about to, or speaks: a screen reader's "Listening" would go into the open microphone.
            setAccessibilityLiveRegion(now == HaleyOrbState.WORKING || now == HaleyOrbState.PROBLEM ? ACCESSIBILITY_LIVE_REGION_POLITE : ACCESSIBILITY_LIVE_REGION_NONE);
            setContentDescription(now.said());
        }
        if (!moves()) rest();
        invalidate();
        go();
    }

    /** Lets a screen reader say what she is doing: one word, politely, and only when it changes. */
    public void tell() {
        told = true;
        setImportantForAccessibility(IMPORTANT_FOR_ACCESSIBILITY_YES);
        setContentDescription(state.said());
    }

    /** Takes her colour again, for a view kept while the owner changed her look. */
    public void recolour() {
        accent = HaleyTone.accent(getContext());
        tone = from = state.tone(accent);
        invalidate();
    }

    public void live(boolean on) {
        live = on;
        go();
    }

    private boolean moves() { return isAttachedToWindow() && getWindowVisibility() == VISIBLE && isShown() && ValueAnimator.areAnimatorsEnabled(); }

    /** Straight to the state's own look, with nothing moving. */
    private void rest() {
        change = 1;
        tone = state.tone(accent);
        speed = state.speed;
        java.util.Arrays.fill(bands, 0);
    }

    private void go() {
        removeCallbacks(step);
        last = 0;
        if (change < 1 && !ValueAnimator.areAnimatorsEnabled()) { rest(); invalidate(); }
        if (moves() && (live && state.moves() || change < 1)) postOnAnimation(step);
    }

    private void step() {
        if (!moves()) { rest(); return; }
        android.view.Display shown = getDisplay();
        if (shown != null && shown.getState() != android.view.Display.STATE_ON) { // the card can stay up behind a dark screen
            last = 0;
            // Off: nothing runs until onScreenStateChanged. Dozing: Android tells no view, so it looks once a second.
            if (shown.getState() != android.view.Display.STATE_OFF) postDelayed(step, 1000);
            return;
        }
        long now = android.os.SystemClock.uptimeMillis();
        float dt = last == 0 ? .016f : Math.min(.05f, (now - last) / 1000f);
        last = now;
        change = Math.min(1, change + dt * 1000 / HaleyTone.MOTION_MS);
        float eased = change * change * (3 - 2 * change);
        tone = HaleyOrbState.mix(from, state.tone(accent), eased);
        speed = fromSpeed + (state.speed - fromSpeed) * eased;
        if (state.moves()) clock += dt * speed; // only the colour changes on the way to rest
        state.cue(clock, eased, bands);
        invalidate();
        // At rest once the colour has arrived: no further frame.
        if (change < 1 || live && state.moves()) postOnAnimation(step);
    }

    @Override protected void onAttachedToWindow() { super.onAttachedToWindow(); go(); }
    @Override protected void onDetachedFromWindow() { removeCallbacks(step); super.onDetachedFromWindow(); }
    @Override public void onVisibilityAggregated(boolean visible) { super.onVisibilityAggregated(visible); go(); }
    @Override public void onScreenStateChanged(int screenState) { super.onScreenStateChanged(screenState); go(); }

    @Override protected void onDraw(Canvas c) {
        float w = getWidth(), h = getHeight(), side = Math.min(w, h);
        if (side <= 0) return;
        float x = w / 2, y = h / 2;
        c.save();
        c.translate(x - side / 2, y - side / 2);
        if (glass != null && c.isHardwareAccelerated() && Build.VERSION.SDK_INT >= 33) glass.draw(c, side, clock, tone, speed, bands);
        else plain(c, side);
        symbol(c, side);
        c.restore();
    }

    /** The same parts without a shader: dark glass, its lit rim, and the tilted ring around it. */
    private void plain(Canvas c, float side) {
        float mid = side / 2, r = mid * (.579f + .017f * (float) Math.sin(clock) + .06f * bands[0]);
        paint.setStyle(Paint.Style.FILL);
        if (glow == null || plainTone != tone || plainSide != side) {
            plainTone = tone;
            plainSide = side;
            float s = mid * .579f;
            glow = new RadialGradient(mid, mid, mid * .93f, new int[]{at(tone, 90), at(tone, 40), 0}, new float[]{.6f, .75f, 1}, Shader.TileMode.CLAMP);
            body = new RadialGradient(mid - s * .3f, mid - s * .42f, s * 1.5f,
                    new int[]{HaleyOrbState.mix(0xFF081929, tone, .4f), 0xFF081929, HaleyOrbState.mix(0xFF081929, tone, .3f)}, new float[]{0, .55f, 1}, Shader.TileMode.CLAMP);
        }
        paint.setShader(glow);
        c.drawCircle(mid, mid, mid * .93f, paint);
        paint.setShader(body);
        c.drawCircle(mid, mid, r, paint);
        paint.setShader(null);
        paint.setStyle(Paint.Style.STROKE);
        paint.setStrokeWidth(Math.max(1.5f, side * .016f));
        paint.setColor(tone);
        c.drawCircle(mid, mid, r, paint);
        paint.setColor(at(tone, 150));
        c.save();
        c.rotate((float) Math.toDegrees(-.35 - .32 * Math.sin(.46 * clock)), mid, mid);
        c.drawOval(mid - mid * .83f, mid - mid * .36f, mid + mid * .83f, mid + mid * .36f, paint);
        c.restore();
    }

    private void symbol(Canvas c, float side) {
        float size = side * .34f, k = size / 144f;
        c.save();
        c.translate((side - size) / 2, (side - size) / 2);
        c.scale(k, k);
        c.translate(-54.4f, -56.8f);
        if (c.isHardwareAccelerated() && Build.VERSION.SDK_INT >= 28) {
            halo.setColor(at(tone, 168));
            halo.setMaskFilter(soft);
            c.drawPath(ring, halo);
            c.drawPath(star, halo);
        }
        if (metal == null || metalTone != tone) metal = new LinearGradient(54.4f, 56.8f, 198.4f, 200.8f,
                new int[]{0xFFFFFFFF, HaleyOrbState.mix(tone, 0xFFFFFFFF, .7f), tone, HaleyOrbState.mix(tone, 0xFFFFFFFF, .65f)},
                new float[]{0, .35f, .75f, 1}, Shader.TileMode.CLAMP);
        metalTone = tone;
        mark.setShader(metal);
        c.drawPath(ring, mark);
        mark.setShader(null);
        float shine = state == HaleyOrbState.SPEAKING ? .12f + .32f * (float) Math.pow(Math.sin(clock * 3.2), 6) : 0;
        mark.setColor(HaleyOrbState.mix(tone, 0xFFFFFFFF, .73f + .27f * shine));
        c.scale(1 + .28f * shine, 1 + .28f * shine, 171, 88);
        c.drawPath(star, mark);
        c.restore();
    }

    private static int at(int color, int alpha) { return color & 0xFFFFFF | alpha << 24; }

    /** Apart, so a phone before Android 13 never loads the shader class. */
    @RequiresApi(33)
    private static final class Glass {
        private final RuntimeShader shader = new RuntimeShader(SOURCE);
        private final Paint fill = new Paint();

        static Glass make() {
            try { return new Glass(); } catch (RuntimeException refused) { return null; }
        }

        void draw(Canvas c, float side, float clock, int tone, float speed, float[] bands) {
            shader.setFloatUniform("resolution", side, side);
            shader.setFloatUniform("clockTime", clock);
            shader.setFloatUniform("tint", (tone >> 16 & 0xFF) / 255f, (tone >> 8 & 0xFF) / 255f, (tone & 0xFF) / 255f);
            shader.setFloatUniform("bands", bands[0], bands[1], bands[2]);
            shader.setFloatUniform("detail", 0);
            shader.setFloatUniform("activity", speed / 4);
            fill.setShader(shader);
            c.drawRect(0, 0, side, side, fill);
        }

        private static final String SOURCE = """
            uniform float2 resolution;
            uniform float clockTime;
            uniform float3 tint;
            uniform float3 bands;
            uniform float detail;
            uniform float activity;

            float line(float d, float width) {
                return 1.0 / (1.0 + d*d/(width*width));
            }

            half4 main(float2 at) {
                float2 p = (at / resolution - .5) * 2.;
                float r = length(p);
                float t = clockTime;
                float radius = .579 + .017*sin(t) + .06*bands.x;
                float d = r-radius;
                float z = sqrt(max(0., 1. - r*r/(radius*radius)));
                float3 n = float3(p/radius, z);
                float lit = max(0., dot(n,float3(-.45,-.62,.64)));
                float edge = 1.-z;
                float inside = 1.-smoothstep(-.006,.006,d);
                float3 glass = tint*(.055+.23*lit*lit+.52*edge*edge)+float3(.02,.025,.07);
                glass += float3(.85,.97,1.)*pow(min(1.,lit),32.)*.77;
                float3 light = glass*inside + tint*(.64*line(d,.008)+.21*line(d,.083));
                float angle = atan(p.y,p.x+.00001);
                float wave = .69 + .007*sin(3.*angle+t)*activity
                    + bands.y*.06*sin(angle*12.-t*3.)+bands.z*.027*sin(31.*angle+t);
                light += tint*line(r-wave,.005)*(.44+bands.y);
                float a = .32*sin(.46*t)+.35;
                float2 q = float2x2(cos(a),sin(a),-sin(a),cos(a))*p;
                float orbit = length(q*float2(1.,2.1+.35*cos(t)))-.83;
                light += tint*line(orbit,.008)*(.9-.72*inside*step(0.,q.y));
                if (detail > .5) {
                    float cell = floor((angle+3.142)*32.);
                    float seed = fract(sin(cell*93.7)*183.1);
                    float dust = length(float2(fract((angle+3.142)*32.)-.5,
                        (r-.73-.16*seed-.04*sin(t+cell))*32.));
                    light += mix(tint,float3(1.),.45)*line(dust,.105)*(.6+.4*sin(cell+t));
                    light += tint*line(r-wave-.05,.003)*(.09+.32*bands.y);
                    light += tint*.012*inside*(1.+cos(240.*p.y-3.*t));
                }
                // Light scattered through the glass behind the crescent.
                light += tint*.23*exp(-34.*(r-.249)*(r-.249))*inside;
                light *= 1.-smoothstep(.93,1.,r);
                return half4(min(light,float3(1.)),max(inside,min(1.,max(light.r,max(light.g,light.b))*1.6)));
            }
            """;
    }
}
