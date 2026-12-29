package com.local.haley.agent;

/** Text on Haley's native surfaces can be read, over a white app and over a black one. */
public final class HaleyPaletteTest {
    static void readable(String name, int ink, int surface) {
        for (int under : new int[]{0xFFFFFFFF, 0xFF000000}) {
            double c = HaleyPalette.contrast(ink, HaleyPalette.over(surface, under));
            if (c < 4.5) throw new AssertionError(name + " " + Integer.toHexString(ink) + " on " + Integer.toHexString(surface) + ": " + c);
        }
    }
    public static void main(String[] a) {
        String[] names = {"glass", "dark", "light"};
        HaleyPalette[] all = {HaleyPalette.GLASS, HaleyPalette.DARK, HaleyPalette.LIGHT};
        for (int i = 0; i < all.length; i++) {
            HaleyPalette p = all[i];
            for (int surface : new int[]{p.surface, p.raised})
                for (int ink : new int[]{p.ink, p.soft, p.warning, p.danger}) readable(names[i], ink, surface);
        }
        // Her classic colour, and each state's own, as text and as the sphere's ring on the glass.
        for (HaleyOrbState s : HaleyOrbState.values()) readable(s.name(), s.tone(0xFF00E5FF), HaleyPalette.GLASS.surface);
        if (HaleyPalette.over(0x80FFFFFF, 0xFF000000) != 0xFF808080 || Math.abs(HaleyPalette.contrast(0xFFFFFFFF, 0xFF000000) - 21) > .01)
            throw new AssertionError("arithmetic");
        System.out.println("HaleyPaletteTest passed");
    }
}
