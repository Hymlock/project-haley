package com.local.haley.agent;

import java.util.List;

/**
 * The capability-aware model answer (closure gate, Offline model availability and choice): each of
 * the five causes is named, a compatible model is offered before a download or online, a blocked
 * model is never offered, and Online off or privacy mode keeps everything on the phone. Run on the
 * PC: javac -d out android/app/src/main/java/com/local/haley/agent/HaleyModelOffer.java
 * tool/HaleyModelOfferTest.java && java -cp out com.local.haley.agent.HaleyModelOfferTest
 */
public final class HaleyModelOfferTest {
    private static int checks;

    private static void has(String what, String text, String part) {
        checks++;
        if (!text.contains(part)) throw new AssertionError(what + ": missing \"" + part + "\" in \"" + text + "\"");
    }

    private static void lacks(String what, String text, String part) {
        checks++;
        if (text.contains(part)) throw new AssertionError(what + ": should not say \"" + part + "\" in \"" + text + "\"");
    }

    private static HaleyModelOffer.Option local(String id, String name, boolean present, String blocked) {
        return new HaleyModelOffer.Option(id, name, false, present, blocked, false, 600L << 20);
    }

    private static HaleyModelOffer.Option online(boolean connected) {
        return new HaleyModelOffer.Option("online", "Online model", true, connected, "", false, 0);
    }

    public static void main(String[] args) {
        HaleyModelOffer.Option flux = local("flux2-klein", "FLUX.2 klein 4B", false, "");
        HaleyModelOffer.Option sdxs = local("sdxs", "SDXS (small)", true, "");
        HaleyModelOffer.State pictures = new HaleyModelOffer.State(List.of(flux, sdxs, online(true)), true, false);

        // Each cause has its own words.
        String missing = HaleyModelOffer.words(pictures, "picture", "flux2-klein", HaleyModelOffer.Kind.MISSING, "");
        has("missing", missing, "FLUX.2 klein 4B is not installed on this phone.");
        has("missing offers the model already here first", missing, "say \"use SDXS (small) for pictures\"".replace("say", "Say"));
        lacks("a ready local model comes before online", missing, "online");
        has("checking", HaleyModelOffer.words(pictures, "picture", "flux2-klein", HaleyModelOffer.Kind.CHECKING, ""), "still being set up");
        has("low memory", HaleyModelOffer.words(pictures, "picture", "flux2-klein", HaleyModelOffer.Kind.LOW_MEMORY, ""), "needs more free memory");
        has("busy", HaleyModelOffer.words(pictures, "picture", "sdxs", HaleyModelOffer.Kind.BUSY, ""), "another model is working right now");
        has("unsupported carries the reason", HaleyModelOffer.words(
            new HaleyModelOffer.State(List.of(local("flux2-klein", "FLUX.2 klein 4B", false, "Needs a 64-bit phone."), online(false)), true, false),
            "picture", "flux2-klein", HaleyModelOffer.Kind.UNSUPPORTED, ""), "cannot run on this phone: needs a 64-bit phone.");

        // A blocked model is never offered; a runnable one that is not installed points to Model Vault.
        HaleyModelOffer.State song = new HaleyModelOffer.State(List.of(
            local("ace-step-4b", "ACE-Step 4B", false, "Needs about 8 GB of memory. This phone has 4."),
            local("ace-step-1.7b", "ACE-Step 1.7B", false, ""), online(true)), true, false);
        String s = HaleyModelOffer.words(song, "song", "ace-step-4b", HaleyModelOffer.Kind.UNSUPPORTED, "");
        lacks("blocked model not offered", s, "use ACE-Step 4B");
        has("installable compatible model named", s, "ACE-Step 1.7B (600 MB) runs on this phone but is not installed yet");
        has("online is a choice, nothing sent", s, "nothing is sent until you do");

        // Online off or privacy mode: nothing goes online, model-free tools still work.
        HaleyModelOffer.State off = new HaleyModelOffer.State(List.of(local("gemma", "Gemma 4 E4B", false, "Needs a 64-bit phone."), online(true)), false, false);
        String o = HaleyModelOffer.words(off, "chat", "gemma", HaleyModelOffer.Kind.UNSUPPORTED, "");
        has("online off", o, "Online features are off, so nothing goes online.");
        has("model-free tools", o, "Everything that needs no model still works.");
        lacks("no online offer when off", o, "use the online model");
        HaleyModelOffer.State privacy = new HaleyModelOffer.State(off.options(), true, true);
        has("privacy", HaleyModelOffer.words(privacy, "chat", "gemma", HaleyModelOffer.Kind.UNSUPPORTED, ""), "Privacy mode keeps this on the phone");
        lacks("privacy offers nothing online", HaleyModelOffer.words(privacy, "chat", "gemma", HaleyModelOffer.Kind.UNSUPPORTED, ""), "use the online model");

        // A model still being set up is not offered as ready.
        HaleyModelOffer.State settling = new HaleyModelOffer.State(List.of(flux,
            new HaleyModelOffer.Option("sdxs", "SDXS (small)", false, true, "", true, 1), online(false)), true, false);
        lacks("settling not offered as ready", HaleyModelOffer.words(settling, "picture", "flux2-klein", HaleyModelOffer.Kind.MISSING, ""), "use SDXS");

        System.out.println("HaleyModelOfferTest: " + checks + " checks passed");
    }
}
