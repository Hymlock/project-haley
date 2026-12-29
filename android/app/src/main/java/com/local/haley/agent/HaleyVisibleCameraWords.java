package com.local.haley.agent;

import java.util.Locale;
import java.util.regex.Pattern;

/** Only a standalone request for the existing visible Haley camera. */
final class HaleyVisibleCameraWords {
    private static final Pattern OPEN = Pattern.compile(
        "^(?:open|show|start) (?:(?:my|the) live camera|(?:the )?live camera|haley(?:'s)? (?:live )?camera)$");
    static boolean opens(String said) {
        if (said == null || said.length() > 140) return false;
        String text = said.trim().toLowerCase(Locale.ROOT).replace('\u2019', '\'')
                .replaceFirst("[!.?]+$", "").replaceAll("\\s+", " ")
                .replaceFirst("^(?:(?:hey )?haley[ ,]+|please |can you |could you )+", "")
                .replaceFirst(",? please$", "");
        return OPEN.matcher(text).matches();
    }
    private HaleyVisibleCameraWords() {}
}
