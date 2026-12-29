package com.local.haley.agent;

/**
 * What Haley recommends on real phone sizes: the production rule (HaleyFit, HaleyModelCatalog,
 * ChatModel) with the phone described by hand. Run on the PC against the compiled app classes.
 */
public final class HaleyFitTest {
    private static final long GIB = 1L << 30;
    private static int checks;

    private static void same(String what, String want, String got) {
        checks++;
        if (!want.equals(got)) throw new AssertionError(what + ": wanted \"" + want + "\", got \"" + got + "\"");
    }

    private static HaleyFit.Phone phone(boolean is64, double gib, String... missing) {
        java.util.Set<String> none = java.util.Set.of(missing);
        return new HaleyFit.Phone(is64, (long) (gib * GIB), e -> !none.contains(e));
    }

    private static void picks(String name, HaleyFit.Phone p, boolean adreno, String... want) {
        String[] jobs = {"speech", "chat", "agent", "route", "picture", "sound", "song", "translate", "wake", "voice", "search"};
        for (int i = 0; i < jobs.length; i++) same(name + " " + jobs[i], want[i], HaleyModelCatalog.recommended(p, adreno, jobs[i]));
        // Whatever is recommended can run there.
        for (int i = 0; i < jobs.length; i++) if (!want[i].isEmpty()) same(name + " runs " + jobs[i], "", HaleyFit.blocked(p, jobs[i], want[i]));
    }

    public static void main(String[] args) {
        // Engines the lean 32-bit download leaves out. HaleyEngines.TRANSLATOR is the M2M100 model's
        // engine only; downloaded Opus-MT language packs are a separate route and still translate there.
        String[] lean = {"haley_chat_basic", "haley_image", "haley_audio", "haley_song", HaleyEngines.TRANSLATOR};
        // Main line (owner, Dec 8 and Dec 12-13): a connected online model leads where the phone's
        // own cannot do the job well; the recommendation names it. It is only used once the owner
        // has connected a provider (Entry.present), and the phone's own takes over offline.
        picks("32-bit 3 GB", phone(false, 2.7, lean), true,
            "online", "online", "online", "online", "online", "online", "online", "online", "zipformer-kws", "phone", "minilm");
        // A 32-bit app never gets a chat model, however much memory the phone has.
        // 8 GB would suit Gemma's listener, which a 32-bit app cannot run: the small one, not online.
        picks("32-bit 8 GB", phone(false, 7.4, lean), true,
            "small", "online", "online", "online", "online", "online", "online", "online", "zipformer-kws", "phone", "minilm");
        picks("64-bit 4 GB", phone(true, 3.6), false,
            "online", "online", "online", "online", "sdxs", "stable-audio-small", "online", "m2m100", "zipformer-kws", "kokoro", "minilm");
        picks("64-bit 2 GB", phone(true, 1.8), false,
            "online", "online", "online", "online", "online", "online", "online", "online", "zipformer-kws", "phone", "minilm");
        picks("64-bit 6 GB", phone(true, 5.5), true,
            "online", "gemma", "gemma", "gemma", "sdxs", "stable-audio-small", "ace-step-1.7b", "m2m100", "zipformer-kws", "kokoro", "minilm");
        // From 8 GB up nothing changes: these are the answers before this rule existed.
        picks("8 GB", phone(true, 7.4), true,
            "gemma", "gemma", "gemma", "gemma", "sdxs", "stable-audio-small", "ace-step-1.7b", "m2m100", "zipformer-kws", "kokoro", "minilm");
        // The integrated catalog before the ABI split (86997ba) uses Gemma
        // for translation from 11 GiB reported. M2M100 remains the fallback.
        same("missing chat translation engine", "m2m100",
            HaleyModelCatalog.recommended(phone(true, 11.2, "haley_chat_basic"), true, "translate"));
        same("no Adreno", "sdxs", HaleyModelCatalog.recommended(phone(true, 11.2), false, "picture"));
        picks("12 GB", phone(true, 11.2), true,
            "nemotron", "nemotron", "nemotron", "nemotron", "flux2-klein", "stable-audio-small", "ace-step-4b", "gemma", "zipformer-kws", "kokoro", "minilm");
        picks("16 GB", phone(true, 15.1), true,
            "nemotron", "gemma", "nemotron", "gemma", "flux2-klein", "stable-audio-small", "ace-step-4b", "gemma", "zipformer-kws", "kokoro", "minilm");
        // Offline, or with no provider connected, the small listener hears first; online is never chosen silently.
        same("speech offline", "small", HaleyListener.order("online", java.util.Set.of(), false).get(0));
        same("speech online connected", "online", HaleyListener.order("online", java.util.Set.of(), true).get(0));
        same("speech offline 8 GB", "gemma", HaleyListener.order("gemma", java.util.Set.of("gemma"), false).get(0));
        for (HaleyModelCatalog.Entry e : HaleyModelCatalog.ALL) {
            same("8 GB runs " + e.job + "/" + e.id, "", HaleyFit.blocked(phone(true, 7.4), e.job, e.id));
        }
        same("8 GB summary", "", HaleyFit.summary(phone(true, 7.4)));
        same("why, 32-bit", "Needs a 64-bit phone.", HaleyFit.blocked(phone(false, 2.7), "chat", "gemma"));
        for (double gib : new double[] {2.7, 7.4}) {
            same("why, picture", HaleyEngines.MISSING, HaleyFit.blocked(phone(false, gib, lean), "picture", "sdxs"));
            same("why, sound", HaleyEngines.MISSING, HaleyFit.blocked(phone(false, gib, lean), "sound", "stable-audio-small"));
            same("why, translate", HaleyEngines.MISSING, HaleyFit.blocked(phone(false, gib, lean), "translate", "m2m100"));
        }
        same("why, memory", "Needs about 6 GB of memory. This phone has 4.", HaleyFit.blocked(phone(true, 3.6), "chat", "gemma"));
        same("why, engine", HaleyEngines.MISSING, HaleyFit.blocked(phone(true, 15, "haley_song"), "song", "ace-step-4b"));
        // An engine that is not here: every entry point answers, none of them crashes.
        same("load", "false", "" + HaleyEngines.load("haley_not_there"));
        LocalChat.setDiagnostics(new byte[] {'x'});
        try { LocalChat.engineBuild(); throw new AssertionError("no engine, yet it answered"); }
        catch (java.io.IOException said) { same("no engine", HaleyFit.NO_CHAT, said.getMessage()); }
        LocalChat.releasePlanner(1);
        new LocalChat().stop();
        System.out.println("HaleyFitTest passed, " + checks + " checks. " + HaleyFit.summary(phone(false, 2.7)));
    }
}
