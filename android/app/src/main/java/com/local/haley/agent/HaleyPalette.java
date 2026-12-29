package com.local.haley.agent;

/**
 * The slate colours of lib/theme/app_theme.dart for what Haley draws outside Flutter, by what each
 * is for. GLASS is everything over other apps (the wake card, its cards and menus, the bubble's
 * bin): always dark and a little see-through, like the Flutter card layer. DARK and LIGHT are her
 * own small windows, picked by HaleyTone.look. Plain Java: tool/HaleyPaletteTest.java keeps every
 * text colour at 4.5:1 or better on its surface.
 */
public final class HaleyPalette {
    static final int SLATE50 = 0xFFF8FAFC, SLATE100 = 0xFFF1F5F9, SLATE300 = 0xFFCBD5E1, SLATE400 = 0xFF94A3B8,
            SLATE600 = 0xFF475569, SLATE700 = 0xFF334155, SLATE800 = 0xFF1E293B, SLATE900 = 0xFF101E2B;
    /** The dimming behind a menu. */
    public static final int SCRIM = 0x6E000000;
    public static final HaleyPalette
            GLASS = new HaleyPalette(0xF0101E2B, 0xFA1E293B, SLATE100, SLATE400, SLATE700, 0xFFF59E0B, 0xFFF87171),
            DARK = new HaleyPalette(SLATE900, SLATE800, SLATE100, SLATE400, SLATE700, 0xFFF59E0B, 0xFFF87171),
            LIGHT = new HaleyPalette(0xFFFFFFFF, SLATE50, SLATE900, SLATE600, SLATE300, 0xFFB45309, 0xFFB91C1C);

    /** A surface, one raised over it, text, quieter text, a hairline, and the two warning colours as text. */
    public final int surface, raised, ink, soft, outline, warning, danger;

    private HaleyPalette(int surface, int raised, int ink, int soft, int outline, int warning, int danger) {
        this.surface = surface;
        this.raised = raised;
        this.ink = ink;
        this.soft = soft;
        this.outline = outline;
        this.warning = warning;
        this.danger = danger;
    }

    /** [top] laid over an opaque [under]. */
    static int over(int top, int under) {
        float a = (top >>> 24) / 255f;
        int out = 0xFF;
        for (int shift = 16; shift >= 0; shift -= 8)
            out = out << 8 | Math.round((top >> shift & 0xFF) * a + (under >> shift & 0xFF) * (1 - a));
        return out;
    }

    /** The WCAG contrast of two opaque colours, 1 to 21. */
    static double contrast(int a, int b) {
        double la = light(a), lb = light(b);
        return (Math.max(la, lb) + .05) / (Math.min(la, lb) + .05);
    }

    private static double light(int c) {
        double sum = 0;
        double[] weight = {.2126, .7152, .0722};
        for (int i = 0; i < 3; i++) {
            double v = (c >> (16 - 8 * i) & 0xFF) / 255.0;
            sum += weight[i] * (v <= .03928 ? v / 12.92 : Math.pow((v + .055) / 1.055, 2.4));
        }
        return sum;
    }
}
