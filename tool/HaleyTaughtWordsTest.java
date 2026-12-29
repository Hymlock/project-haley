package com.local.haley.agent;

import java.util.List;

/** PC checks for HaleyTaughtWords: the owner's own skills come before the card's quick answers. */
public final class HaleyTaughtWordsTest {
    public static void main(String[] args) {
        List<String> names = List.of("Battery look", "play {item} in VLC", "{words}", "night \u0441\u043f\u0438");
        for (String yes : List.of("record macro battery look", "Save macro.", "run macro anything", "teach Haley my rock station", "cancel the macro",
                "battery look", "Battery look please", "open my battery look", "play the full list in VLC", "run battery look macro", "night \u0441\u043f\u0438"))
            if (!HaleyTaughtWords.takes(yes, names)) throw new AssertionError("a skill: " + yes);
        for (String no : List.of("battery", "how's the battery looking", "look at the battery", "start recording", "stop recording", "play something", "record a song", "what time is it", ""))
            if (HaleyTaughtWords.takes(no, names)) throw new AssertionError("not a skill: " + no);
        System.out.println("PASS taught words");
    }
}
