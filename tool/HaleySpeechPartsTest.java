package com.local.haley.agent;

import java.util.List;

public final class HaleySpeechPartsTest {
    static void same(String text, int parts) {
        List<String> got = HaleySpeechParts.split(text);
        assert String.join(" ", got).equals(text.trim().replaceAll("\\s+", " ")) : got;
        assert got.size() == parts : got;
    }
    public static void main(String[] a) {
        same("", 0);
        same("Okay.", 1);
        same("Okay. I did that.", 1);
        same("The sky is blue because of scattering. Shorter wavelengths bounce around far more than the long ones do. "
                + "That is why blue reaches your eyes from every direction. Neat.", 3);
        same("Dr. Smith lives on St. Mary street and wakes at 5 a.m. every day. He likes it there very much.", 2);
        same("It is 3.5 miles away from the house. Drive safe.", 1);
        same("J. R. Tolkien wrote it a very long time ago in Oxford", 1);
        same("This one sentence goes on for a long while without stopping anywhere that matters, and then it carries on with "
                + "more and more words about the weather, the garden, the roof, the dog and the mail, until it is finally over.", 2);
    }
}
