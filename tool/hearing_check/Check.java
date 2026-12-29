package com.local.haley.agent.memory;

/**
 * Host check for the wake panel's hearing correction (HaleyHearing.correct), with the same
 * cases as test/haley_hearing_test.dart so the Java and Dart sides hear alike. Run with the
 * real org.json jar and android.jar on the class path:
 * javac -cp json.jar;android.jar -d out HaleyHearing.java SealedMemoryStore.java AndroidKeystoreAead.java Check.java
 */
public final class Check {
    static int fails = 0;
    static void expect(boolean ok, String what) {
        System.out.println((ok ? "ok   " : "FAIL ") + what);
        if (!ok) fails++;
    }

    public static void main(String[] a) throws Exception {
        HaleyHearing.Vocabulary v = new HaleyHearing.Vocabulary();
        for (String n : new String[] {"Walmart", "Walgreens", "Kroger", "Costco", "Target"}) v.add(n);
        HaleyHearing.addMemory(v, "{\"schema\":2,\"entries\":[{\"id\":\"1\",\"kind\":\"fact\",\"subject\":\"gym\","
                + "\"value\":\"Planet Fitness\",\"version\":1,\"updated\":1}],"
                + "\"layers\":{\"vocab\":{\"walmort\":\"walmort\",\"major\":\"Meijer\"}}}");
        expect(HaleyHearing.soundKey("walmort").equals(HaleyHearing.soundKey("walmart")), "same sound key as Dart");
        expect(HaleyHearing.correct(v, "is the nearest wal mart open?").equals("is the nearest Walmart open?"), "split name joined");
        expect(HaleyHearing.correct(v, "how far is walgreen").equals("how far is Walgreens"), "singular snapped");
        expect(HaleyHearing.correct(v, "when does planet fitnes close").equals("when does Planet Fitness close"), "remembered name");
        expect(HaleyHearing.correct(v, "is major open").equals("is Meijer open"), "taught word");
        expect(HaleyHearing.correct(v, "find walmort reviews").equals("find walmort reviews"), "kept as the owner said");
        expect(HaleyHearing.correct(v, "what time is it").equals("what time is it"), "ordinary words untouched");
        expect(HaleyHearing.correct(v, "text Sam saying meet at walmrt").equals("text Sam saying meet at walmrt"), "message body untouched");
        v.personal.clear();
        expect(HaleyHearing.correct(v, "is my nearest WALMORT open").equals("is my nearest Walmart open"), "WALMORT snapped");
        HaleyHearing.Vocabulary au = new HaleyHearing.Vocabulary();
        au.add("Audible");
        expect(HaleyHearing.correct(au, "PLAY MY BOOK INAUDIBLE").equals("PLAY MY BOOK in Audible"), "a small word run into a name keeps both");
        expect(HaleyHearing.guesses(au, "PLAY MY BOOK INAUDIBLE", 2).isEmpty(), "and the second listen leaves it to that rule");
        // Level 4 inputs.
        HaleyHearing.Vocabulary m = new HaleyHearing.Vocabulary();
        m.add("Gabriel"); m.add("Walmart");
        for (String c : new String[] {"send", "text", "message", "a", "open", "is", "local", "saying"}) m.commands.add(c);
        expect(HaleyHearing.unknownWords(m, "SIN GABRIEL A TEX MESSAGE").equals(java.util.Arrays.asList("sin", "tex")), "unknown words found");
        expect(HaleyHearing.unknownWords(m, "send Gabriel a text message").isEmpty(), "a clear request has none, so the model is not asked");
        expect(HaleyHearing.unknownWords(m, "text Gabriel saying blorp flarn").isEmpty(), "the owner's own content is not weighed");
        expect(HaleyHearing.namesNear(m, java.util.Arrays.asList("gabe", "wallmard")).containsAll(java.util.Arrays.asList("Gabriel", "Walmart")), "near names offered to the model");
        // Level 2: a second listen leaning toward the near name; the recogniser's score decides.
        HaleyHearing.Vocabulary w = new HaleyHearing.Vocabulary();
        for (String n : new String[] {"Walmart", "Home Depot", "Costco"}) w.add(n);
        java.util.List<String> asked = new java.util.ArrayList<>();
        HaleyHearing.Decoder agrees = hw -> { asked.add(hw); return new HaleyHearing.Trial("IS MY NEAREST WALMART OPEN", -0.30f); };
        expect(HaleyHearing.rescore(w, "is my nearest wolmert open", -0.25f, agrees).equals("is my nearest Walmart open"), "level 2 keeps the name the audio supports");
        expect(asked.size() == 1 && asked.get(0).equals("WALMART :2.0"), "level 2 asks with one boosted name: " + asked);
        HaleyHearing.Decoder poor = hw -> new HaleyHearing.Trial("IS MY NEAREST WALMART OPEN", -0.90f);
        expect(HaleyHearing.rescore(w, "is my nearest wolmert open", -0.25f, poor).equals("is my nearest wolmert open"), "level 2 refuses a poorly scored reading");
        HaleyHearing.Decoder ignores = hw -> new HaleyHearing.Trial("IS MY NEAREST WOLMERT OPEN", -0.20f);
        expect(HaleyHearing.rescore(w, "is my nearest wolmert open", -0.25f, ignores).equals("is my nearest wolmert open"), "level 2 needs the name in the re-reading");
        asked.clear();
        expect(HaleyHearing.rescore(w, "what time is it", -0.2f, agrees).equals("what time is it") && asked.isEmpty(), "no near name, no second listen");
        expect(HaleyHearing.rescore(w, "where is the home deepot?", Float.NaN, hw -> new HaleyHearing.Trial("WHERE IS THE HOME DEPOT", Float.NaN))
                .equals("where is the Home Depot?"), "two-word name, punctuation kept, no scores");
        expect(HaleyHearing.rescore(w, "remember to say wolmert", -0.2f, agrees).equals("remember to say wolmert"), "dictated words untouched");
        if (fails > 0) { System.out.println(fails + " FAILED"); System.exit(1); }
        System.out.println("ALL PASS");
    }
}
