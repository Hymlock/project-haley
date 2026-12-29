package com.local.haley.agent;

import android.content.Context;
import java.io.IOException;
import java.util.function.Predicate;

/**
 * What this phone can run. One rule for every model: {@link #blocked} gives "" when it can run
 * here, or the reason it cannot, in the owner's words. Nothing is hidden because of it; the model
 * screen shows the reason, and the job goes to the next model that can run, or online.
 *
 * Only what is certain not to run is blocked. The memory figures are what Android reports, which
 * is a little under the figure on the box ("4 GB" reports about 3.6).
 */
final class HaleyFit {
    private HaleyFit() {}

    private static final double GIB = 1024d * 1024 * 1024;
    /** Under this, or on a 32-bit phone, Haley sets herself up online first. */
    private static final double WEAK_GIB = 3.2;

    /** The phone: whether Haley runs as a 64-bit app, the phone's memory, and the engines she has. */
    record Phone(boolean is64, long memory, Predicate<String> engine) {
        boolean weak() { return !is64 || memory < WEAK_GIB * GIB; }
        /** Memory as the box says it: 2.7 reported is a 3 GB phone. */
        long sold() { return (long) Math.ceil(memory / GIB); }
    }

    /** One model's needs: a 64-bit phone, memory reported, memory as sold, and the engine. */
    private record Need(boolean only64, double gib, int sold, String engine) {}

    private static final Need NOTHING = new Need(false, 0, 0, "");

    private static Need need(String job, String id) {
        switch (job) {
            // Each chat model is one file larger than a 32-bit app can ever open.
            case HaleyModelCatalog.CHAT: case HaleyModelCatalog.AGENT: case HaleyModelCatalog.ROUTE:
                return "nemotron".equals(id) ? new Need(true, 7, 8, "haley_chat_basic") : new Need(true, 5, 6, "haley_chat_basic");
            case HaleyModelCatalog.SPEECH:
                return "gemma".equals(id) ? new Need(true, 5, 6, "haley_chat_basic")
                    : "nemotron".equals(id) ? new Need(false, 3.2, 4, "") : NOTHING;
            case HaleyModelCatalog.PICTURE:
                return "flux2-klein".equals(id) ? new Need(false, 7, 8, "haley_image") : new Need(false, 3.2, 4, "haley_image");
            // Gemma plus its picture reader, held together: the same 7 GiB boundary LocalVision used.
            case HaleyModelCatalog.VISION: return new Need(true, 7, 8, "haley_chat_basic");
            case HaleyModelCatalog.SOUND: return new Need(false, 3.2, 4, "haley_audio");
            case HaleyModelCatalog.SONG:
                return "ace-step-4b".equals(id) ? new Need(true, 7, 8, "haley_song") : new Need(true, 5, 6, "haley_song");
            case HaleyModelCatalog.TRANSLATE:
                // Conversation models translate through their own engine.
                if ("gemma".equals(id) || "nemotron".equals(id)) return need(HaleyModelCatalog.CHAT, id);
                return new Need(false, 3.2, 4, HaleyEngines.TRANSLATOR);
            default: return NOTHING;
        }
    }

    /** "" when [id] can do [job] on [phone], otherwise why not. */
    static String blocked(Phone phone, String job, String id) {
        if (HaleyModelCatalog.ONLINE.equals(id)) return "";
        Need n = need(job, id);
        if (n.only64 && !phone.is64) return "Needs a 64-bit phone.";
        // Before memory: more memory would not help when the engine is not here.
        if (!n.engine.isEmpty() && !phone.engine.test(n.engine)) return HaleyEngines.MISSING;
        if (phone.memory < n.gib * GIB) {
            return "Needs about " + n.sold + " GB of memory. This phone has " + phone.sold() + ".";
        }
        return "";
    }

    private static volatile Phone here;
    /** The app, once any check has seen it, so a context-free engine check can still honor privacy. */
    private static volatile Context app;

    static Phone phone(Context c) {
        Phone p = here;
        if (p == null) {
            Context app = c.getApplicationContext() == null ? c : c.getApplicationContext();
            HaleyFit.app = app;
            here = p = new Phone(android.os.Process.is64Bit(), ChatModel.totalMemory(app), e -> HaleyEngines.has(app, e));
        }
        return p;
    }

    static String blocked(Context c, String job, String id) { return blocked(phone(c), job, id); }

    static boolean weak(Context c) { return phone(c).weak(); }

    /** Stops a job before it starts when its model cannot run here. */
    static void require(Context c, String job, String id) throws IOException {
        String why = blocked(c, job, id);
        if (!why.isEmpty()) throw new IOException(HaleyModelNeed.words(c, job, id, HaleyModelOffer.Kind.UNSUPPORTED, why));
    }

    static final String NO_CHAT = "This phone answers questions online. Connect an online model in Settings, Model provider.";

    /** [NO_CHAT], unless Online is off or privacy mode is on: then it never suggests going online. */
    static String noChatHere(Context c) {
        android.content.SharedPreferences f = c.getApplicationContext().getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE);
        if (f.getBoolean("flutter.local_first_privacy_mode", false)) {
            return "This phone cannot run a chat model, and privacy mode keeps conversation on the phone. Phone controls, timers, calls and messages still work.";
        }
        if (!f.getBoolean("flutter.haley_online_allowed", false)) {
            return "This phone cannot run a chat model, and Online features are off, so nothing goes online. Phone controls, timers, calls and messages still work.";
        }
        return NO_CHAT;
    }

    /** [noChatHere] where the app is known, else [NO_CHAT] (host tests, before any check). */
    static String noChatHere() {
        Context c = app;
        return c == null ? NO_CHAT : noChatHere(c);
    }

    static final String NO_ANSWER = "I could not reach your online model just now. Phone controls, timers, calls and messages still work.";

    /** True when no chat model can run on this phone at all, so conversation is online only. */
    static boolean onlineOnly(Context c) {
        for (ChatModel.Known k : ChatModel.KNOWN) {
            if (blocked(c, HaleyModelCatalog.CHAT, ChatModel.idOf(k)).isEmpty()) return false;
        }
        return true;
    }

    /** Why there is no answer from a chat model on the phone. */
    static String noChat(Context c) {
        return onlineOnly(c) ? noChatHere(c)
            : HaleyModelNeed.words(c, HaleyModelCatalog.CHAT, HaleyModelCatalog.first(c, HaleyModelCatalog.CHAT), HaleyModelOffer.Kind.MISSING, "");
    }

    /** What to tell the owner about this phone; "" on a phone that runs everything the usual way. */
    static String summary(Phone phone) {
        if (!phone.weak()) return "";
        return "This is a " + (phone.is64 ? "" : "32-bit ") + "phone with " + phone.sold() + " GB of memory, so Haley runs online first here. "
            + "On the phone: the wake word, listening, her voice, phone controls and memory search. "
            + "Online, with your own provider: conversation, planning and translation.";
    }
}
