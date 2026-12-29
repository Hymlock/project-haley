package com.local.haley.agent;

/** Job 13: only a plain yes or no answers a wake photo read-back. Run on the PC. */
public final class HaleyPhotoReplyTest {
    public static void main(String[] args) {
        int checks = 0;
        for (String yes : new String[] {"Yes", "yes.", "Haley, yes please", "send it", "Go ahead!", "yep"}) {
            if (!HaleyPhotoReply.yes(yes) || HaleyPhotoReply.no(yes)) throw new AssertionError("yes: " + yes);
            checks++;
        }
        for (String no : new String[] {"No", "no thanks", "Keep it on the phone.", "don't send it", "cancel", "never mind"}) {
            if (!HaleyPhotoReply.no(no) || HaleyPhotoReply.yes(no)) throw new AssertionError("no: " + no);
            checks++;
        }
        for (String other : new String[] {"yes and close it", "yes what time is it", "is it going to rain", "the provider says yes",
                "yes yes", "", "stop", "okay", "sure"}) {
            if (HaleyPhotoReply.yes(other) || HaleyPhotoReply.no(other)) throw new AssertionError("other: " + other);
            checks++;
        }
        if (HaleyPhotoReply.yes(null) || HaleyPhotoReply.no(null)) throw new AssertionError("null");
        System.out.println("HaleyPhotoReplyTest passed, " + (checks + 1) + " checks.");
    }
}
