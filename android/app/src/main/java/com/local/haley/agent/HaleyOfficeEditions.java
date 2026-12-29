package com.local.haley.agent;

import java.util.Locale;
import java.util.Set;

/**
 * What each edition of the Office engine may do. One switch per limit, so it is easy to turn back on.
 * <p>
 * Slides on 32-bit: editing a presentation ended the engine on the 32-bit Motorola (Dec 29). The
 * cause was the 32-bit engine's UNO call bridge (callVirtualMethod lost its call target to the
 * argument registers), fixed in the engine build, so slides edit on 32-bit again. The switch stays
 * so view-only can come back in one line if a 32-bit engine ever needs it.
 */
public final class HaleyOfficeEditions {
    private HaleyOfficeEditions() {}

    /** true opens slides to view only on 32-bit. */
    public static final boolean SLIDES_VIEW_ONLY_ON_32_BIT = false;

    public static final String SLIDES_VIEW_ONLY_SAYS =
            "Editing slides isn't available in the 32-bit version yet, so this presentation is open to view only.";

    private static final Set<String> SLIDES = Set.of("pptx", "ppt", "odp", "fodp", "pps", "ppsx", "potx", "otp");

    /** True when [name] opens to view only on this phone. */
    public static boolean viewOnly(String name) {
        if (!SLIDES_VIEW_ONLY_ON_32_BIT || android.os.Process.is64Bit() || name == null) return false;
        int dot = name.lastIndexOf('.');
        return dot >= 0 && SLIDES.contains(name.substring(dot + 1).toLowerCase(Locale.ROOT));
    }
}
