package com.local.haley.agent;

public final class HaleySoundReviewWordsTest {
    public static void main(String[] args) {
        if (HaleySoundReviewWords.parse("set that as my ringtone") != HaleySoundReviewWords.Kind.RINGTONE
                || HaleySoundReviewWords.parse("set that sound as my ringtone") != HaleySoundReviewWords.Kind.RINGTONE)
            throw new AssertionError("ringtone");
        if (HaleySoundReviewWords.parse("use this clip as my alarm tone") != HaleySoundReviewWords.Kind.ALARM)
            throw new AssertionError("alarm");
        if (HaleySoundReviewWords.parse("set my alarm for seven") != null
                || HaleySoundReviewWords.parse("set this as my ringtone then play") != null)
            throw new AssertionError("unrelated or compound");
        for (String yes : new String[] {
                "use that chime as my notification sound but ask me first",
                "set this sound as my notification sound",
                "make that clip my notification tone ask me first"
        }) if (!HaleySoundReviewWords.notification(yes)) throw new AssertionError(yes);
        for (String no : new String[] {
                "yes", "set this sound as my ringtone",
                "tell me how to use that chime as my notification sound",
                "use that chime as my notification sound then open the calendar"
        }) if (HaleySoundReviewWords.notification(no)) throw new AssertionError(no);
        System.out.println("7 sound-review phrase checks passed.");
    }
}
