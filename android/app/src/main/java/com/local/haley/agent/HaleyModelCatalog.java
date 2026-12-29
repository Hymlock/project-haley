package com.local.haley.agent;

import android.content.Context;
import android.content.SharedPreferences;
import java.io.File;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

/**
 * Every model Haley can use, by job, and the owner's picks for each job: Primary, Secondary and
 * Fallback. Primary does the job. Secondary stands in when the Primary is not on the phone.
 * Fallback is the last resort. A job's engine asks {@link #order} and takes the first model that
 * is on the phone, so nothing is hard-wired to one model. Models live in their own folders under
 * the phone's models folder (HaleyModelStore); none is packed in the app.
 */
public final class HaleyModelCatalog {
    private HaleyModelCatalog() {}

    public static final String SPEECH = "speech", CHAT = "chat", AGENT = "agent", PICTURE = "picture",
            SOUND = "sound", SONG = "song", TRANSLATE = "translate", WAKE = "wake", VOICE = "voice", SEARCH = "search",
            ROUTE = "route", LANGUAGES = "languages", VISION = "vision";
    public static final String[] SLOTS = {"primary", "secondary", "fallback"};
    public static final String ONLINE = "online";
    /** The phone's built-in voice: offered only where Haley's own is too heavy (HaleyFit.weak). */
    static final String PHONE = "phone";
    private static final String PREFS = "haley_models";

    /** One model for one job. [files] are {folder, file, size}; size 0 means any size. */
    public static final class Entry {
        public final String job, id, name, note;
        public final boolean wired;
        final Object[][] files;
        /** {folder, file} of each file, for Model Vault's lookups. */
        String[][] fileKeys() {
            String[][] out = new String[files.length][];
            for (int i = 0; i < files.length; i++) out[i] = new String[]{"models/" + files[i][0], (String) files[i][1]};
            return out;
        }
        Entry(String job, String id, String name, String note, boolean wired, Object[]... files) {
            this.job = job; this.id = id; this.name = name; this.note = note; this.wired = wired; this.files = files;
        }
        /** A model reached over the internet (the owner's provider and key); it has no files. */
        public boolean online() { return ONLINE.equals(id); }
        public boolean present(Context c) {
            if (!blocked(c).isEmpty()) return false;
            if (online()) return SPEECH.equals(job) ? HaleyOnlineEars.ready(c) : MADE_BY.containsKey(job) ? !madeBy(c, job).isEmpty() : onlineReady(c);
            if (PHONE.equals(id)) return HaleyFit.weak(c);
            for (Object[] f : files) {
                if (!HaleyModelStore.has(c, (String) f[0], (String) f[1], ((Number) f[2]).longValue())) return false;
            }
            return true;
        }
        public String blocked(Context c) {
            // One rule for every local model on every phone (HaleyFit): 64-bit, memory and engine.
            return online() ? "" : HaleyFit.blocked(c, job, id);
        }
        public long bytes() {
            long n = 0;
            for (Object[] f : files) n += ((Number) f[2]).longValue();
            return n;
        }
        public String folder() { return files.length == 0 ? "" : (String) files[0][0]; }
    }

    private static final Object[] GEMMA = {"gemma-4-e4b", "gemma-4-E4B-it-Q4_0.gguf", 4_590_807_392L},
            BOLT = {"nemotron-3.5-bolt-e4b", "Nemotron-3.5-Bolt-E4B-Q4_K_M.gguf", 6_180_446_624L};

    /** In each job, the order here is the order used when the owner has made no pick. */
    public static final List<Entry> ALL = List.of(
        new Entry(SPEECH, "nemotron", "Nemotron Speech 0.6B", "Writes while you speak. About 0.2 s after you stop.", true,
            new Object[]{"nemotron-speech-0.6b", "encoder.int8.onnx", 652_916_849L}),
        new Entry(SPEECH, "gemma", "Gemma 4 hearing directly", "The chat model listens itself. No extra model in memory. About 1.4 s.", true,
            GEMMA, new Object[]{"gemma-4-e4b", "mmproj-gemma-4-E4B-it-Q8_0.gguf", 559_874_848L}),
        // Used by itself only while no strong listener is on the phone (HaleyListener.order); otherwise it is the owner's pick.
        new Entry(SPEECH, ONLINE, "Online listening", "Your connected service writes down what you say. What is heard after her name is sent to that service. About a second. The small recogniser takes over when it cannot be reached.", true),
        new Entry(SPEECH, "small", "Small recogniser", "Small and fast, but mishears names and quick speech.", true,
            new Object[]{"voice-zipformer-small", "encoder.onnx", 70_108_816L}),
        new Entry(CHAT, "gemma", "Gemma 4 E4B", "General conversation.", true, GEMMA),
        new Entry(CHAT, "nemotron", "Nemotron 3.5 Bolt E4B", "Tuned for tools and steps.", true, BOLT),
        // Never used unless the owner puts it in a slot: what is said then goes to that provider.
        new Entry(CHAT, ONLINE, "Online model", "Your provider's model, from Settings, Model provider. What you say is sent to that provider. Memories stay on the phone. Haley answers on the phone when it cannot be reached.", true),
        // The skill router (HaleySkillRouter): which model reads a request no instant rule took and
        // names the skill for it. Online leads once it is set up; a phone model is asked only when it
        // is already in memory, because a cold load there was killed by the phone (Dec 10).
        new Entry(ROUTE, ONLINE, "Online model", "Reads requests no rule took and picks the skill. The request and the names of a few skills are sent to your provider. Fast, about a second.", true),
        new Entry(ROUTE, "gemma", "Gemma 4 E4B", "On the phone. Asked only while it is already loaded, so a request never waits for a load.", true, GEMMA),
        new Entry(ROUTE, "nemotron", "Nemotron 3.5 Bolt E4B", "On the phone. Asked only while it is already loaded, so a request never waits for a load.", true, BOLT),
        new Entry(AGENT, "nemotron", "Nemotron 3.5 Bolt E4B", "Tuned for tools and steps.", true, BOLT),
        new Entry(AGENT, "gemma", "Gemma 4 E4B", "General conversation.", true, GEMMA),
        new Entry(AGENT, ONLINE, "Online model", "Your provider's model plans each step. The request and what the step needs to see are sent to that provider. Memories stay on the phone, and every action still runs here with the same confirmations. Haley plans on the phone when it cannot be reached.", true),
        // Understanding an existing photo is distinct from making or editing a picture.
        new Entry(VISION, "gemma-vision", "Gemma 4 picture reader",
            "Understands photos and camera previews on the phone. Needs Gemma and its vision file. Reading text and QR codes does not need it.", true,
            GEMMA, new Object[]{LocalChat.EARS_FOLDER, LocalChat.EARS_FILE, LocalChat.EARS_SIZE}),
        // FLUX is first (owner, Dec 6): about two minutes for a 512 by 512 picture on the RedMagic's
        // graphics chip (126 s; 385 s on the processor alone). Where it cannot use the graphics chip
        // (Haley not in front, or no working graphics build) and the owner has not picked it by hand,
        // LocalImage makes the picture with the small model instead. Changing a picture always uses FLUX.
        new Entry(PICTURE, "flux2-klein", "FLUX.2 klein 4B", "The best pictures (512 by 512), and changes a picture you already have. About two minutes a picture on a phone like this one.", true,
            new Object[]{"flux2-klein-4b", "flux-2-klein-4b-Q4_0.gguf", 2_460_378_560L},
            new Object[]{"flux2-klein-4b", "Qwen3-4B-Q4_K_M.gguf", 2_497_281_312L},
            new Object[]{"flux2-klein-4b", "flux2-vae.safetensors", 336_213_556L}),
        new Entry(PICTURE, "sdxs", "SDXS (small)", "A simpler 384 by 384 picture in about ten seconds. Used when the best model is missing or would be slow.", true,
            new Object[]{"sdxs", "haley-sdxs-q4_0.gguf", 576_414_176L}),
        // Leads like the other online models once a connected service makes pictures (owner, Dec 6 and 12);
        // HaleyPictures asks it, and the phone's own model makes the picture when it cannot.
        new Entry(PICTURE, ONLINE, "Online pictures", "Your connected service makes the picture, in seconds. Only your description is sent, and the service may charge your account. Changing a picture you have stays on the phone.", true),
        new Entry(SOUND, "stable-audio-small", "Stable Audio Open Small", "Sound effects and short clips.", true,
            new Object[]{"stable-audio-open-small-q4", "stable-audio-open-small-dit-0.3B-v1.0-Q4_K_M.gguf", 232_533_984L},
            new Object[]{"stable-audio-open-small-q4", "stable-audio-open-small-oobleck-v1.0-Q4_K_M.gguf", 94_141_888L},
            new Object[]{"stable-audio-open-small-q4", "t5-base-encoder-0.1B-v1.0-Q4_K_M.gguf", 70_578_016L}),
        // Songs (ACE-Step 1.5). The large planner is first (owner, Dec 10); the medium one stays a
        // choice for phones with less room. Both share the text reader, the renderer and the decoder.
        new Entry(SOUND, ONLINE, "Online sounds", "Your connected service makes the sound. Only your description is sent, and the service may charge your account.", true),
        new Entry(SONG, "ace-step-4b", "ACE-Step 1.5, large planner (4B)", "Songs with sung words or instrumental. The best lyrics and singing. About 7 GB of files.", true,
            new Object[]{"ace-step-1.5", "acestep-5Hz-lm-4B-Q8_0.gguf", 4_457_323_648L},
            new Object[]{"ace-step-1.5", "acestep-v15-turbo-Q4_K_M.gguf", 1_445_710_272L},
            new Object[]{"ace-step-1.5", "Qwen3-Embedding-0.6B-Q8_0.gguf", 784_144_960L},
            new Object[]{"ace-step-1.5", "vae-BF16.gguf", 337_420_928L}),
        new Entry(SONG, "ace-step-1.7b", "ACE-Step 1.5, medium planner (1.7B)", "The same songs with a smaller planner. About 4.5 GB of files. Used when the large planner is not on the phone.", true,
            new Object[]{"ace-step-1.5", "acestep-5Hz-lm-1.7B-Q8_0.gguf", 1_975_837_568L},
            new Object[]{"ace-step-1.5", "acestep-v15-turbo-Q4_K_M.gguf", 1_445_710_272L},
            new Object[]{"ace-step-1.5", "Qwen3-Embedding-0.6B-Q8_0.gguf", 784_144_960L},
            new Object[]{"ace-step-1.5", "vae-BF16.gguf", 337_420_928L}),
        new Entry(SONG, ONLINE, "Online songs", "Your connected service makes the song. Only your words for it are sent, and the service may charge your account.", true),
        // The conversation model translates far better than the small translator ("good morning" became
        // "Buen mañana", "peanuts" became "pine"), so it leads where this phone can run it. The small one
        // knows more languages, works while the phone is locked, and takes over whenever it cannot answer.
        new Entry(TRANSLATE, "gemma", "Gemma 4 E4B", "The conversation model translates, on the phone. Much more natural. The small translator takes over while the phone is locked or the model is busy.", true, GEMMA),
        new Entry(TRANSLATE, "nemotron", "Nemotron 3.5 Bolt E4B", "The tools model translates, on the phone, when it is also your conversation model.", true, BOLT),
        new Entry(TRANSLATE, "m2m100", "M2M100 418M", "A small offline translator for 100 languages. Quick, but it gets some everyday phrases wrong.", true,
            new Object[]{"m2m100-418m", "encoder_model_quantized.onnx", 0L},
            new Object[]{"m2m100-418m", "decoder_model_merged_quantized.onnx", 0L}),
        new Entry(TRANSLATE, ONLINE, "Online model", "Your provider's model translates. The text is sent to that provider. The phone translates when it cannot be reached.", true),
        new Entry(WAKE, "zipformer-kws", "Wake word spotter", "Always on, tiny. Listens only for the wake phrase.", true,
            new Object[]{"wake-zipformer", "encoder.onnx", 4_807_159L}),
        new Entry(VOICE, "kokoro", "Kokoro v1.0", "The speaking voice, built in. Voices are chosen in Voice settings.", true,
            new Object[]{"kokoro-multi-lang-v1_0", "model.onnx", 0L}),
        new Entry(VOICE, PHONE, "This phone's own voice", "Android's built-in offline voice for a phone with little memory.", true),
        // The interpreter's ear: the listeners above know only English.
        new Entry(LANGUAGES, "whisper-turbo", "Whisper large v3 turbo", "Hears and writes 99 languages. Needs about 1.5 GB of memory while it works.", true,
            new Object[]{"whisper-turbo", "turbo-encoder.int8.onnx", 674_716_297L}, new Object[]{"whisper-turbo", "turbo-decoder.int8.onnx", 361_080_764L},
            new Object[]{"whisper-turbo", "turbo-tokens.txt", 816_730L}),
        new Entry(LANGUAGES, "whisper-base", "Whisper base", "Hears and writes 99 languages. Small and quick, with more mistakes.", true,
            new Object[]{"whisper-base", "base-encoder.int8.onnx", 29_120_534L}, new Object[]{"whisper-base", "base-decoder.int8.onnx", 130_672_026L},
            new Object[]{"whisper-base", "base-tokens.txt", 816_730L}),
        new Entry(SEARCH, "minilm", "MiniLM L6", "Finds the memories that matter to a request.", true,
            new Object[]{"minilm-l6-v2", "model_qint8_arm64.onnx", 0L}));

    /**
     * True when online features are on, privacy mode is off, and a provider, key and model are set (the Dart settings
     * keep this flag current; the key itself stays sealed and is never read here).
     */
    static boolean onlineReady(Context c) {
        SharedPreferences f = c.getApplicationContext().getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE);
        return f.getBoolean("flutter.haley_online_allowed", false) && f.getBoolean("flutter.haley_online_ready", false)
            && !f.getBoolean("flutter.local_first_privacy_mode", false);
    }

    /** Jobs that only some services can do, and where the Dart settings keep the connected one that can. */
    private static final Map<String, String> MADE_BY = Map.of(
        PICTURE, "flutter.haley_online_pictures", SOUND, "flutter.haley_online_sounds", SONG, "flutter.haley_online_songs");

    /** Jobs Haley cannot do online with any service yet: their online model is not listed or suggested. A maker built for one takes it out of here. */

    /** The connected service that does [job], or "". */
    private static String madeBy(Context c, String job) {
        SharedPreferences f = c.getApplicationContext().getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE);
        if (!f.getBoolean("flutter.haley_online_allowed", false) || f.getBoolean("flutter.local_first_privacy_mode", false)) return "";
        String by = f.getString(MADE_BY.get(job), "");
        return by == null ? "" : by;
    }

    private static String onlineLabel(Context c) {
        String s = c.getApplicationContext().getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
                .getString("flutter.haley_online_label", "");
        return s == null ? "" : s;
    }

    /** What a job stays on while the owner has chosen no Primary; not a pick ({@link #hold}). */
    private static final String STAYS = ".stays";
    /** The suggestion the owner downloaded in the walkthrough: it leads once it is here; not a pick ({@link #take}). */
    private static final String TAKES = ".takes";
    private static final String BEFORE = "haley_models_before";
    private static volatile boolean moved;

    private static SharedPreferences prefs(Context c) {
        if (!moved) { moved = true; ChatModel.moveOldChoice(c); }
        return c.getApplicationContext().getSharedPreferences(PREFS, Context.MODE_PRIVATE);
    }

    public static List<Entry> of(String job) {
        List<Entry> out = new ArrayList<>();
        for (Entry e : ALL) if (e.job.equals(job)) out.add(e);
        return out;
    }

    /** Every model, the owner's own last. */
    private static List<Entry> every() {
        List<Entry> out = new ArrayList<>(ALL);
        out.addAll(HaleyOwnModels.entries());
        return out;
    }

    private static Entry entry(String job, String id) {
        for (Entry e : every()) if (e.job.equals(job) && e.id.equals(id)) return e;
        return null;
    }

    /** The owner's pick for a slot, or "" when none. */
    public static String pick(Context c, String job, String slot) {
        if (VOICE.equals(job)) return SLOTS[0].equals(slot) && HaleyVoiceChoice.chosen(c) ? voiceNow(c) : "";
        HaleyOwnModels.all(c);
        String id = prefs(c).getString(job + "." + slot, "");
        return id != null && entry(job, id) != null ? id : "";
    }

    private static String voiceNow(Context c) { return "kokoro"; }

    /** Sets a pick ("" clears it). A model moved into one slot leaves the others. The newest Primary wins. */
    public static boolean setPick(Context c, String job, String slot, String id) {
        boolean known = false;
        for (String s : SLOTS) known |= s.equals(slot);
        if (!known || (!id.isEmpty() && entry(job, id) == null)) return false;
        if (VISION.equals(job) && !id.isEmpty() && !entry(job, id).blocked(c).isEmpty()) return false;
        // The speaking voice has one setting, shared with Voice settings.
        if (VOICE.equals(job)) {
            if (!SLOTS[0].equals(slot)) return true;
            return id.isEmpty() ? HaleyVoiceChoice.automatic(c) : id.equals(voiceNow(c)) || HaleyVoiceChoice.set(c, HaleyVoiceChoice.DEFAULT_KOKORO);
        }
        SharedPreferences.Editor edit = prefs(c).edit();
        if (slot.equals(SLOTS[0])) edit.remove(job + STAYS).remove(job + TAKES);
        before(c).edit().clear().apply(); // a newer choice: what a re-run cleared is no longer the last word
        for (String s : SLOTS) {
            if (!s.equals(slot) && !id.isEmpty() && id.equals(pick(c, job, s))) edit.remove(job + "." + s);
        }
        if (id.isEmpty()) edit.remove(job + "." + slot); else edit.putString(job + "." + slot, id);
        edit.apply();
        if (PICTURE.equals(job) && LocalImage.FLUX.equals(id)) HaleyAccel.forgive(c, "picture-flux");
        return true;
    }

    /**
     * Who stands in each of a job's three places now: the owner's pick where they made one, else the
     * best model left for it that can be used (null when there is none). A place the owner left alone
     * stays automatic whatever they put in the others. Once they chose the Primary, an online model is
     * never put behind it by itself: it is used from a place they gave it.
     */
    static Entry[] places(Context c, String job) {
        Entry[] out = new Entry[SLOTS.length];
        boolean mine = usablePick(c, job);
        if (mine) for (int i = 0; i < out.length; i++) {
            Entry chosen = entry(job, pick(c, job, SLOTS[i]));
            if (chosen != null && HaleyFit.blocked(c, job, chosen.id).isEmpty()) out[i] = chosen;
        }
        return fill(out, usable(c, defaultOrder(c, job)));
    }

    /** The empty places of [picks], from [auto] in its order. */
    static Entry[] fill(Entry[] picks, List<Entry> auto) {
        Entry[] out = picks.clone();
        List<Entry> taken = new ArrayList<>(java.util.Arrays.asList(picks));
        boolean led = picks[0] != null, any = false;
        for (Entry e : picks) any |= e != null;
        for (int i = 0; i < out.length; i++) {
            if (out[i] != null) continue;
            for (Entry e : auto) {
                if (taken.contains(e) || e.online() && any && (led || i > 0)) continue;
                out[i] = e;
                taken.add(e);
                break;
            }
        }
        return out;
    }

    private static List<Entry> usable(Context c, List<Entry> all) {
        List<Entry> out = new ArrayList<>(all);
        out.removeIf(e -> !e.wired || !e.present(c));
        return out;
    }

    /** The job's models in the order to try them: the three places, then the rest in catalog order. */
    public static List<Entry> order(Context c, String job) {
        if (!usablePick(c, job)) return defaultOrder(c, job);
        List<Entry> out = new ArrayList<>();
        for (Entry e : places(c, job)) if (e != null && !out.contains(e)) out.add(e);
        // An online model is only ever used from a place.
        for (Entry e : of(job)) if (!out.contains(e) && !e.online()) out.add(e);
        return runnable(c, out);
    }

    /** Only what this phone can run; may be empty, and then the job has no model here. */
    private static List<Entry> runnable(Context c, List<Entry> all) {
        List<Entry> out = new ArrayList<>(all);
        out.removeIf(e -> !HaleyFit.blocked(c, e.job, e.id).isEmpty());
        return out;
    }

    /**
     * A model file is on its way: what does each job it could take now stays on that job, so a model
     * that lands never takes one by itself (owner, Dec 12: "it shouldn't automatically change the
     * pick"). This is not a pick: the job stays automatic, a service connected later still leads it,
     * and it ends when the owner chooses a Primary, sets the job to automatic or re-runs the picker.
     */
    static void hold(Context c, String dir, String file) {
        for (Entry e : ALL) {
            boolean uses = false;
            for (Object[] f : e.files) uses |= dir.equals("models/" + f[0]) && file.equals(f[1]);
            if (!uses || VOICE.equals(e.job) || e.present(c) || !pick(c, e.job, SLOTS[0]).isEmpty()) continue;
            String now = first(c, e.job);
            if (!now.isEmpty()) prefs(c).edit().putString(e.job + STAYS, now).apply();
        }
    }

    private static List<Entry> defaultOrder(Context c, String job) {
        List<Entry> out = bestOrder(c, job);
        stay(out, entry(job, prefs(c).getString(job + STAYS, "")));
        Entry taken = entry(job, prefs(c).getString(job + TAKES, ""));
        if (taken != null && taken.present(c)) stay(out, taken);
        return out;
    }

    /**
     * The owner took the phone's own suggestion for [job] by downloading it in the walkthrough. It
     * leads when it is here, ahead of what {@link #hold} kept, and until then nothing changes. It is
     * not stored as a pick: a pick counts as chosen by hand, which would force FLUX on the processor.
     */
    public static boolean take(Context c, String job, String id) {
        Entry e = entry(job, id);
        if (e == null || e.online()) return false;
        if (VOICE.equals(job)) return setPick(c, job, SLOTS[0], id);
        before(c).edit().clear().apply();
        return prefs(c).edit().remove(job + "." + SLOTS[0]).putString(job + TAKES, id).commit();
    }

    /** [held] goes first among the phone's own models; an online one it was on goes first of all. */
    static void stay(List<Entry> order, Entry held) {
        if (held == null || !order.remove(held)) return;
        int at = 0;
        while (!held.online() && at < order.size() && order.get(at).online()) at++;
        order.add(at, held);
    }

    /**
     * The order a job runs in when the owner has set none (owner, Dec 8: a new install must
     * already know this phone's order). Primary is the model recommended for this phone (memory
     * and graphics chip), then the rest in catalog order. Nothing is written: the owner's own
     * picks are the only thing ever stored, so a later start, update or import can never
     * reorder them, and a default never counts as "picked by hand" (which would force FLUX on
     * the processor, for example). Voice is left to Voice settings (Kokoro Emma, then Heart).
     */
    private static List<Entry> bestOrder(Context c, String job) {
        List<Entry> ranked = new ArrayList<>();
        if (VOICE.equals(job)) {
            ranked.add(entry(job, voiceNow(c)));
            for (Entry e : of(job)) if (!ranked.contains(e)) ranked.add(e);
            return ranked;
        }
        if (SPEECH.equals(job)) {
            java.util.Set<String> here = new java.util.HashSet<>();
            for (Entry e : of(job)) if (!e.online() && e.present(c)) here.add(e.id);
            for (String id : HaleyListener.order(recommended(c, job), here, HaleyOnlineEars.ready(c))) ranked.add(entry(job, id));
            return ranked;
        }
        // Owner, Dec 8: a large online model the owner connected (Online features on and a
        // provider set up) is stronger than the phone's models at what it can do, so it leads;
        // the phone's models follow and still answer offline. This holds for every job.
        // Priced generation is selected expressly as Primary, never recommended automatically.
        boolean after = TRANSLATE.equals(job);
        if (!after && !SOUND.equals(job) && !SONG.equals(job)) {
            for (Entry e : of(job)) if (e.online() && e.present(c)) ranked.add(e);
        }
        Entry best = entry(job, recommended(c, job));
        if (best != null && !best.online()) ranked.add(best);
        for (Entry e : of(job)) if (!ranked.contains(e) && !e.online()) ranked.add(e);
        if (after) for (Entry e : of(job)) if (e.online() && e.present(c)) ranked.add(e);
        return runnable(c, ranked);
    }

    /** Clears every pick the owner made, so each job follows this phone's best order again. */
    public static boolean clearPicks(Context c) {
        Map<String, String> was = picks(c);
        boolean ok = write(before(c), was) && prefs(c).edit().clear().commit();
        try { HaleyDiagnostics.init(c); HaleyDiagnostics.line("model picker re-run: picks cleared"); }
        catch (RuntimeException ignored) { }
        return ok;
    }

    private static SharedPreferences before(Context c) {
        return c.getApplicationContext().getSharedPreferences(BEFORE, Context.MODE_PRIVATE);
    }

    private static boolean write(SharedPreferences to, Map<String, String> all) {
        SharedPreferences.Editor e = to.edit().clear();
        for (Map.Entry<String, String> p : all.entrySet()) if (!p.getKey().equals(VOICE)) e.putString(p.getKey(), p.getValue());
        return e.commit();
    }

    /** Every choice as it stands, for putting it back exactly. */
    public static Map<String, String> picks(Context c) {
        Map<String, String> out = new HashMap<>();
        for (Map.Entry<String, ?> p : prefs(c).getAll().entrySet()) if (p.getValue() instanceof String s) out.put(p.getKey(), s);
        out.put(VOICE, HaleyVoiceChoice.saved(c));
        return out;
    }

    public static boolean putBack(Context c, Map<String, String> was) {
        if (!write(prefs(c), was)) return false;
        before(c).edit().clear().apply();
        String voice = was.get(VOICE);
        if (voice != null && !voice.equals(HaleyVoiceChoice.saved(c))) {
            if (voice.isEmpty()) HaleyVoiceChoice.automatic(c); else HaleyVoiceChoice.set(c, voice);
        }
        return true;
    }

    /** What the last re-run cleared, put back; false when nothing was, or the owner has chosen since. */
    public static boolean putBackCleared(Context c) {
        Map<String, String> was = new HashMap<>();
        for (Map.Entry<String, ?> p : before(c).getAll().entrySet()) if (p.getValue() instanceof String s) was.put(p.getKey(), s);
        return !was.isEmpty() && putBack(c, was);
    }

    /** What a re-run would do: for each job with a choice of the owner's, or one kept still, its first model now and then. */
    public static List<Map<String, String>> rerunPlan(Context c) {
        List<Map<String, String>> out = new ArrayList<>();
        java.util.Set<String> jobs = new java.util.LinkedHashSet<>();
        for (Entry e : ALL) jobs.add(e.job);
        for (String job : jobs) {
            boolean set = !prefs(c).getString(job + STAYS, "").isEmpty() || !prefs(c).getString(job + TAKES, "").isEmpty();
            for (String s : SLOTS) set |= !pick(c, job, s).isEmpty();
            if (!set || VOICE.equals(job)) continue;
            Entry now = places(c, job)[0], then = fill(new Entry[SLOTS.length], usable(c, bestOrder(c, job)))[0];
            out.add(Map.of("job", job, "from", now == null ? "" : name(c, now), "to", then == null ? "" : name(c, then)));
        }
        return out;
    }

    /** The name shown and spoken for [e] (an online one by its provider's label). */
    static String nameOf(Context c, Entry e) { return name(c, e); }

    private static String name(Context c, Entry e) {
        String label = !e.online() ? "" : SPEECH.equals(e.job) ? HaleyOnlineEars.label(c) : MADE_BY.containsKey(e.job) ? madeBy(c, e.job) : onlineLabel(c);
        return label.isEmpty() ? e.name : "Online: " + label;
    }

    /** True when the owner chose at least one place of [job]. */
    private static boolean usablePick(Context c, String job) {
        for (String s : SLOTS) {
            String id = pick(c, job, s);
            if (!id.isEmpty() && HaleyFit.blocked(c, job, id).isEmpty()) return true;
        }
        return false;
    }

    /** The id of the first model in the job's order that is on the phone and has an engine, or "". */
    public static String first(Context c, String job) {
        for (Entry e : order(c, job)) if (e.wired && e.present(c)) return e.id;
        return "";
    }

    /** The first of them that runs on the phone itself, for when the online one gives nothing; or "". */
    public static String firstHere(Context c, String job) {
        for (Entry e : order(c, job)) if (!e.online() && e.wired && e.present(c)) return e.id;
        return "";
    }

    /** Every model that can do [job] now, in the order to try them. */
    public static List<String> line(Context c, String job) {
        List<String> out = new ArrayList<>();
        for (Entry e : order(c, job)) if (e.wired && e.present(c)) out.add(e.id);
        return out;
    }

    private static String key(Object[] f) { return f[0] + "/" + f[1]; }

    /**
     * The files that are this model's own: all of its files except those a smaller model also
     * needs (Gemma hearing is Gemma plus its hearing file; deleting the hearing leaves Gemma).
     */
    private static List<Object[]> own(Entry e) {
        List<Object[]> out = new ArrayList<>();
        for (Object[] f : e.files) {
            boolean kept = false;
            for (Entry other : ALL) {
                if (other.files.length >= e.files.length) continue;
                for (Object[] g : other.files) kept |= key(g).equals(key(f));
            }
            if (!kept) out.add(f);
        }
        return out;
    }

    /** Other models that stop working when this one's files are deleted (they share a file). */
    private static List<String> alsoLost(Entry e) {
        List<String> out = new ArrayList<>();
        for (Entry other : ALL) {
            if (other == e || (other.id.equals(e.id) && other.name.equals(e.name))) continue;
            boolean shares = false;
            for (Object[] f : own(e)) for (Object[] g : other.files) shares |= key(g).equals(key(f));
            if (shares && !out.contains(other.name)) out.add(other.name);
        }
        return out;
    }

    /** Model Vault items (checked downloads) that bring this model's files, or none. */
    private static List<String> downloads(Entry e) {
        List<String> out = new ArrayList<>();
        for (Object[] f : e.files) {
            for (HaleyModelVault.Item i : HaleyModelVault.ITEMS) {
                if (i.dir().equals("models/" + f[0]) && i.file().equals(f[1]) && !out.contains(i.id())) out.add(i.id());
            }
        }
        if (HaleyOwnModels.is(e.id)) return new ArrayList<>(List.of(e.id));
        if (out.size() != e.files.length) return new ArrayList<>();
        // The small files that go with them (word lists, settings): everything else in the same
        // folders that no model lists as its own.
        for (Object[] f : e.files) {
            for (HaleyModelVault.Item i : HaleyModelVault.ITEMS) {
                if (!i.dir().equals("models/" + f[0]) || out.contains(i.id())) continue;
                boolean listed = false;
                for (Entry other : ALL) for (Object[] g : other.files) listed |= i.dir().equals("models/" + g[0]) && i.file().equals(g[1]);
                if (!listed) out.add(i.id());
            }
        }
        return out;
    }

    /**
     * The model of a job that suits this phone best, from what the phone is: its memory and
     * whether its graphics chip is one the picture engine can use. One per job; the screen
     * marks it "Recommended". It never changes a pick.
     */
    public static String recommended(Context c, String job) {
        return recommended(HaleyFit.phone(c), LocalChat.adreno(), job);
    }

    /** "online" when nothing for this job can run on the phone and a provider can do it; "" when nothing can. */
    static String recommended(HaleyFit.Phone phone, boolean adreno, String job) {
        if (VOICE.equals(job) && phone.weak()) return PHONE;
        String best = usual(phone.memory(), adreno, job);
        if (!best.isEmpty() && HaleyFit.blocked(phone, job, best).isEmpty()) return best;
        if (SPEECH.equals(job)) return "small"; // always runs, and leaves the memory to the rest
        String online = "";
        for (Entry e : of(job)) {
            if (e.online()) online = e.id;
            else if (HaleyFit.blocked(phone, job, e.id).isEmpty()) return e.id;
        }
        return online;
    }

    /** The best model by memory and graphics chip, before asking whether it can run at all. */
    private static String usual(long ram, boolean adreno, String job) {
        long gib = 1024L * 1024 * 1024;
        switch (job) {
            case CHAT: case AGENT: case ROUTE: {
                ChatModel.Known k = ChatModel.order(job.equals(AGENT) ? ChatModel.Role.AGENT : ChatModel.Role.CHAT, ram).get(0);
                return k.file().equals(GEMMA[1]) ? "gemma" : "nemotron";
            }
            // The conversation model, where this phone has the memory for it.
            case TRANSLATE: return ram >= 11 * gib ? "gemma" : "m2m100";
            // The streaming recogniser is another 0.7 GB in memory beside the chat model.
            case SPEECH: return ram >= 11 * gib ? "nemotron" : ram >= 7 * gib ? "gemma" : ONLINE; // better than the small one, which takes over offline
            // FLUX needs about 6 GB while it works and a graphics chip its engine can use.
            // The large song planner needs about 5 GB while it writes; the medium one about 2.5 GB.
            case SONG: return ram >= 11 * gib ? "ace-step-4b" : "ace-step-1.7b";
            case LANGUAGES: return ram >= 11 * gib ? "whisper-turbo" : "whisper-base";
            case PICTURE: return ram >= 11 * gib && adreno ? "flux2-klein" : "sdxs";
            // HaleyFit decides whether it can run here; recommended() then moves on when it cannot.
            case VISION: return "gemma-vision";
            default: {
                List<Entry> all = of(job);
                return all.isEmpty() ? "" : all.get(0).id;
            }
        }
    }

    /**
     * Deletes this model's own files from the phone. Only ever called from the owner's confirmed
     * tap. Returns the bytes freed, or -1 when the model is unknown. The picks stay: the next
     * model in the job's order takes over, and this one is used again if its files come back.
     */
    public static long delete(Context c, String job, String id) {
        Entry e = entry(job, id);
        if (e == null) return -1;
        if (HaleyOwnModels.is(id)) HaleyOwnModels.remove(c, id); // nothing is left to list once its file is gone
        long freed = 0;
        for (Object[] f : own(e)) {
            File dir = HaleyModelStore.dir(c, (String) f[0]);
            if (dir == null) continue;
            File file = new File(dir, (String) f[1]);
            long size = file.length();
            if (file.isFile() && file.delete()) freed += size;
        }
        try { HaleyDiagnostics.init(c); HaleyDiagnostics.line("model deleted " + job + "/" + id + " freedBytes=" + freed); }
        catch (RuntimeException ignored) { }
        return freed;
    }

    /**
     * Why none of the models that use this file can run here, or "" when one can (Model Vault then
     * offers it). A file no model lists (a word list, settings) goes with its folder's models.
     */
    static String blockedFile(Context c, String dir, String file) {
        String why = "", folderWhy = "";
        boolean listed = false, folderRuns = false;
        for (Entry e : ALL) {
            boolean uses = false, beside = false;
            for (Object[] f : e.files) {
                if (!dir.equals("models/" + f[0])) continue;
                beside = true;
                uses |= file.equals(f[1]);
            }
            if (!beside) continue;
            String b = HaleyFit.blocked(c, e.job, e.id);
            if (uses) {
                if (b.isEmpty()) return "";
                listed = true;
                why = b;
            }
            if (b.isEmpty()) folderRuns = true; else folderWhy = b;
        }
        return listed ? why : folderRuns ? "" : folderWhy;
    }

    /** For the model selection screen. */
    public static List<Map<String, Object>> describe(Context c) {
        List<Map<String, Object>> out = new ArrayList<>();
        File base = c.getExternalFilesDir(null);
        HaleyOwnModels.all(c);
        Map<String, Entry[]> at = new HashMap<>();
        for (Entry e : every()) {
            if (PHONE.equals(e.id) && !HaleyFit.weak(c)) continue;
            Map<String, Object> m = new HashMap<>();
            m.put("job", e.job); m.put("id", e.id); m.put("name", name(c, e)); m.put("note", e.note);
            m.put("online", e.online());
            m.put("own", HaleyOwnModels.is(e.id));
            m.put("blocked", e.blocked(c));
            m.put("wired", e.wired); m.put("present", e.present(c)); m.put("bytes", e.bytes());
            m.put("folder", "models/" + e.folder());
            String slot = "";
            Entry[] places = at.computeIfAbsent(e.job, j -> places(c, j));
            for (int i = 0; i < places.length; i++) if (places[i] != null && places[i].id.equals(e.id)) slot = SLOTS[i];
            m.put("slotAuto", !slot.isEmpty() && !e.id.equals(pick(c, e.job, slot)));
            m.put("slot", slot);
            m.put("inUse", e.id.equals(first(c, e.job)));
            m.put("recommended", e.id.equals(recommended(c, e.job)));
            long own = 0, there = 0;
            for (Object[] f : own(e)) {
                own += ((Number) f[2]).longValue();
                File dir = HaleyModelStore.dir(c, (String) f[0]);
                File file = dir == null ? null : new File(dir, (String) f[1]);
                if (file != null && file.isFile()) there += file.length();
            }
            m.put("ownBytes", there);
            m.put("alsoLost", alsoLost(e));
            m.put("downloads", downloads(e));
            out.add(m);
        }
        Map<String, Object> where = new HashMap<>();
        where.put("job", ""); where.put("root", base == null ? "" : new File(base, "models").getPath());
        where.put("cleared", !before(c).getAll().isEmpty());
        where.put("compare", HaleyListener.compare(c));
        where.put("summary", HaleyFit.summary(HaleyFit.phone(c)));
        out.add(where);
        return out;
    }
}
