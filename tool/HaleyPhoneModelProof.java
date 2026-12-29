package com.local.haley.agent;

import java.util.Set;

public final class HaleyPhoneModelProof {
    private static final long GIB = 1L << 30;
    private static final String[] JOBS = {"speech","chat","agent","route","picture","vision","sound","song","translate","languages","wake","voice","search"};
    public static void main(String[] args) {
        var missing = Set.of("haley_chat_basic", "haley_image", "haley_audio", "haley_song");
        profile("Motorola", new HaleyFit.Phone(false, (long)(2.7 * GIB), e -> !missing.contains(e)),
            "online online online online online - online online online whisper-base zipformer-kws phone minilm");
        profile("RedMagic", new HaleyFit.Phone(true, (long)(14.8 * GIB), e -> true),
            "nemotron gemma nemotron gemma flux2-klein gemma-vision stable-audio-small ace-step-4b gemma whisper-turbo zipformer-kws kokoro minilm");
        require(HaleyListener.order("online", Set.of(), false).get(0).equals("small"), "offline recognizer");
        require(HaleyListener.order("online", Set.of(), true).get(0).equals("online"), "approved online recognizer");
        require(HaleyListener.order("nemotron", Set.of("nemotron"), false).get(0).equals("nemotron"), "available local recognizer");
    }
    private static void profile(String name, HaleyFit.Phone phone, String expected) {
        var picks = expected.split(" ");
        for (int i = 0; i < JOBS.length; i++) {
            String job = JOBS[i];
            String pick = HaleyModelCatalog.recommended(phone, true, job);
            require(picks[i].equals(pick.isEmpty() ? "-" : pick), name + " " + job + ": expected " + picks[i] + ", found " + pick);
            require(pick.isEmpty() || HaleyFit.blocked(phone, job, pick).isEmpty(), name + " " + job + " is blocked");
            System.out.println(name + "\\t" + job + "\\t" + pick);
        }
    }
    private static void require(boolean ok, String why) { if (!ok) throw new AssertionError(why); }
}
