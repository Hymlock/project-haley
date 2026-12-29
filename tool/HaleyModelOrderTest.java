package com.local.haley.agent;

import android.content.Context;
import android.content.SharedPreferences;
import java.io.File;
import java.lang.reflect.Field;
import java.nio.ByteBuffer;
import java.nio.channels.FileChannel;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardOpenOption;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;

/**
 * The owner's model rules, run on the production classes (HaleyModelCatalog, ChatModel, LocalSong)
 * with a stand-in for Android's storage only. Run on the PC against the compiled app classes; the
 * argument is a scratch folder on a disk that can hold sparse files.
 */
public final class HaleyModelOrderTest {
    private static int checks;

    private static void same(String what, Object want, Object got) {
        checks++;
        if (!want.equals(got)) throw new AssertionError(what + ": wanted " + want + ", got " + got);
    }

    /** Android's small settings store, in memory. */
    private static final class Store implements SharedPreferences, SharedPreferences.Editor {
        final Map<String, Object> all = new HashMap<>();
        public Map<String, ?> getAll() { return new HashMap<>(all); }
        public String getString(String k, String d) { return all.get(k) instanceof String s ? s : d; }
        public Set<String> getStringSet(String k, Set<String> d) { return d; }
        public int getInt(String k, int d) { return all.get(k) instanceof Integer i ? i : d; }
        public long getLong(String k, long d) { return all.get(k) instanceof Long l ? l : d; }
        public float getFloat(String k, float d) { return d; }
        public boolean getBoolean(String k, boolean d) { return all.get(k) instanceof Boolean b ? b : d; }
        public boolean contains(String k) { return all.containsKey(k); }
        public Editor edit() { return this; }
        public void registerOnSharedPreferenceChangeListener(OnSharedPreferenceChangeListener l) { }
        public void unregisterOnSharedPreferenceChangeListener(OnSharedPreferenceChangeListener l) { }
        private Editor put(String k, Object v) { all.put(k, v); return this; }
        public Editor putString(String k, String v) { return put(k, v); }
        public Editor putStringSet(String k, Set<String> v) { return put(k, v); }
        public Editor putInt(String k, int v) { return put(k, v); }
        public Editor putLong(String k, long v) { return put(k, v); }
        public Editor putFloat(String k, float v) { return put(k, v); }
        public Editor putBoolean(String k, boolean v) { return put(k, v); }
        public Editor remove(String k) { all.remove(k); return this; }
        public Editor clear() { all.clear(); return this; }
        public boolean commit() { return true; }
        public void apply() { }
    }

    /** Made without Android's constructor, which only throws on a PC. */
    private static final class Phone extends android.content.ContextWrapper {
        Map<String, Store> stores;
        File files;
        Phone() { super(null); }
        @Override public Context getApplicationContext() { return this; }
        @Override public SharedPreferences getSharedPreferences(String name, int mode) { return stores.computeIfAbsent(name, n -> new Store()); }
        @Override public File getExternalFilesDir(String type) { return files; }
        @Override public File getNoBackupFilesDir() { return files; }
        @Override public File getFilesDir() { return files; }
    }

    private static Phone c;

    private static void file(HaleyModelCatalog.Entry e, boolean here) throws Exception {
        for (Object[] f : e.files) {
            Path p = HaleyModelStore.dir(c, (String) f[0]).toPath().resolve((String) f[1]);
            Files.deleteIfExists(p);
            if (!here) continue;
            Files.createDirectories(p.getParent());
            long size = Math.max(1, ((Number) f[2]).longValue());
            try (FileChannel out = FileChannel.open(p, StandardOpenOption.CREATE_NEW, StandardOpenOption.WRITE, StandardOpenOption.SPARSE)) {
                out.write(ByteBuffer.wrap(new byte[1]), size - 1);
            }
        }
    }

    private static void here(String job, String id, boolean here) throws Exception {
        for (HaleyModelCatalog.Entry e : HaleyModelCatalog.ALL) if (e.job.equals(job) && e.id.equals(id)) file(e, here);
    }

    private static void online(boolean on) {
        SharedPreferences.Editor f = c.getSharedPreferences("FlutterSharedPreferences", 0).edit();
        f.putBoolean("flutter.haley_online_allowed", on).putBoolean("flutter.haley_online_ready", on)
                .putString("flutter.haley_online_label", "Grok").putString("flutter.haley_online_pictures", "xAI (Grok)");
    }

    private static void pick(String job, String slot, String id) { same("pick", true, HaleyModelCatalog.setPick(c, job, slot, id)); }
    private static void fresh() { c.stores.remove("haley_models"); c.stores.remove("haley_models_before"); }
    private static String first(String job) { return HaleyModelCatalog.first(c, job); }

    private static String places(String job) {
        StringBuilder out = new StringBuilder();
        for (HaleyModelCatalog.Entry e : HaleyModelCatalog.places(c, job)) {
            boolean mine = false;
            if (e != null) for (String s : HaleyModelCatalog.SLOTS) mine |= e.id.equals(HaleyModelCatalog.pick(c, job, s));
            out.append(out.length() == 0 ? "" : " ").append(e == null ? "-" : e.id + (mine ? "" : "*"));
        }
        return out.toString();
    }

    private static String chat(ChatModel.Role role) {
        ChatModel.Known k = ChatModel.present(c, role);
        return k == null ? "" : ChatModel.idOf(k);
    }

    private static Object field(Class<?> of, String name, Object set) throws Exception {
        Field f = of.getDeclaredField(name);
        f.setAccessible(true);
        if (set != null) f.set(null, set);
        return f.get(null);
    }

    /** A 12 GB, 64-bit phone with every engine, where the app knows how to ask (HaleyFit). */
    private static void strongPhone() throws Exception {
        try {
            Class<?> fit = Class.forName("com.local.haley.agent.HaleyFit"), phone = Class.forName("com.local.haley.agent.HaleyFit$Phone");
            java.lang.reflect.Constructor<?> make = phone.getDeclaredConstructor(boolean.class, long.class, java.util.function.Predicate.class);
            make.setAccessible(true);
            field(fit, "here", make.newInstance(true, 12L << 30, (java.util.function.Predicate<String>) e -> true));
        } catch (ClassNotFoundException everyPhoneRunsAll) { /* this version asks nothing */ }
    }

    public static void main(String[] args) throws Exception {
        Field u = sun.misc.Unsafe.class.getDeclaredField("theUnsafe");
        u.setAccessible(true);
        c = (Phone) ((sun.misc.Unsafe) u.get(null)).allocateInstance(Phone.class);
        c.stores = new HashMap<>();
        c.files = Files.createTempDirectory(Path.of(args[0]), "models").toFile();
        strongPhone();
        try { run(); }
        finally {
            try (var all = Files.walk(c.files.toPath())) { for (Path p : all.sorted(java.util.Comparator.reverseOrder()).toList()) Files.delete(p); }
        }
        System.out.println("HaleyModelOrderTest passed, " + checks + " checks.");
    }

    private static void run() throws Exception {
        // The hidden choice of older versions becomes a place, once, and is gone.
        c.getSharedPreferences("haley_chat_model", 0).edit().putString("preferred", "gemma");
        here("chat", "gemma", true);
        here("chat", "nemotron", true);
        same("old choice moved", "gemma", HaleyModelCatalog.pick(c, "chat", "primary"));
        same("old choice gone", false, c.getSharedPreferences("haley_chat_model", 0).contains("preferred"));
        pick("chat", "primary", "nemotron");
        same("the newest Primary wins over it", "nemotron", chat(ChatModel.Role.CHAT));
        ChatModel.setPreferred(c, "gemma");
        same("switch to Gemma is the same place", "gemma nemotron -", places("chat"));
        online(true);
        pick("chat", "primary", "nemotron");
        pick("chat", "secondary", "online");
        ChatModel.setPreferred(c, "gemma");
        same("and moves the owner's own places down", "gemma nemotron online", places("chat"));
        online(false);
        fresh();

        // Online leads only while connected; a pick beats it; a place is needed for online after that.
        String own = first("chat");
        online(true);
        same("connected online leads", "online", first("chat"));
        same("places by themselves", "online* " + own + "* " + (own.equals("gemma") ? "nemotron" : "gemma") + "*", places("chat"));
        online(false);
        same("not connected", own, first("chat"));
        online(true);
        pick("chat", "primary", "gemma");
        same("the owner's Primary first", "gemma nemotron* -", places("chat"));
        pick("chat", "secondary", "online");
        pick("chat", "fallback", "nemotron");
        same("three picks", "gemma online nemotron", places("chat"));
        here("chat", "gemma", false);
        same("the Secondary takes over", "online", first("chat"));
        online(false);
        same("then the Fallback", "nemotron", first("chat"));
        same("the chat engine agrees", "nemotron", chat(ChatModel.Role.CHAT));
        same("other jobs keep their own order", "", HaleyModelCatalog.pick(c, "agent", "primary"));
        here("chat", "gemma", true);
        same("the chat engine agrees again", first("chat"), chat(ChatModel.Role.CHAT));
        pick("chat", "primary", "nemotron");
        same("a moved model leaves its old place", "", HaleyModelCatalog.pick(c, "chat", "fallback"));
        online(true);
        pick("chat", "primary", "");
        same("one place back to automatic, the other kept", "gemma* online nemotron*", places("chat").replace("nemotron* online gemma*", "gemma* online nemotron*"));
        fresh();

        // A download holds the job where it is, and that is not a pick.
        online(false);
        here("picture", "flux2-klein", false);
        here("picture", "sdxs", true);
        same("only the small one", "sdxs* - -", places("picture"));
        HaleyModelCatalog.hold(c, "models/flux2-klein-4b", "flux-2-klein-4b-Q4_0.gguf");
        here("picture", "flux2-klein", true);
        same("what landed takes nothing", "sdxs* flux2-klein* -", places("picture"));
        same("no pick was stored", "", HaleyModelCatalog.pick(c, "picture", "primary"));
        // The walkthrough's suggestion, downloaded there: it leads when it is here, and is no pick by hand.
        java.util.Map<String, String> held = HaleyModelCatalog.picks(c);
        here("picture", "flux2-klein", false);
        HaleyModelCatalog.take(c, "picture", "flux2-klein");
        same("until it lands nothing changes", "sdxs* - -", places("picture"));
        HaleyModelCatalog.hold(c, "models/flux2-klein-4b", "flux-2-klein-4b-Q4_0.gguf");
        here("picture", "flux2-klein", true);
        same("then it leads", "flux2-klein* sdxs* -", places("picture"));
        same("and may still hand over to the small one", "", HaleyModelCatalog.pick(c, "picture", "primary"));
        online(true);
        same("a service connected later leads it too", "online* flux2-klein* sdxs*", places("picture"));
        online(false);
        pick("picture", "primary", "sdxs");
        pick("picture", "primary", "");
        here("picture", "flux2-klein", true);
        HaleyModelCatalog.putBack(c, held);
        same("undone exactly", "sdxs* flux2-klein* -", places("picture"));
        online(true);
        same("a service connected later still leads", "online* sdxs* flux2-klein*", places("picture"));
        same("the phone's own behind it", "sdxs", HaleyModelCatalog.firstHere(c, "picture"));
        pick("picture", "primary", "flux2-klein");
        same("a pick in the job's own section wins", "flux2-klein", first("picture"));
        same("and not in another job", "online", first("chat"));
        fresh();
        here("speech", "small", true);
        HaleyModelCatalog.hold(c, "models/nemotron-speech-0.6b", "encoder.int8.onnx");
        here("speech", "nemotron", true);
        same("the stronger listener waits for the owner", "small* nemotron* -", places("speech"));
        pick("speech", "secondary", "nemotron");
        same("a Secondary does not end it", "small* nemotron -", places("speech"));
        pick("speech", "secondary", "");
        pick("speech", "primary", "");
        same("automatic again does", "nemotron* small* -", places("speech"));
        fresh();

        // Songs follow the order.
        here("song", "ace-step-4b", true);
        here("song", "ace-step-1.7b", true);
        for (String id : List.of("ace-step-1.7b", "ace-step-4b")) {
            pick("song", "primary", id);
            same("the song planner", id.endsWith("4b"), LocalSong.planner(c).file().contains("4B"));
        }
        pick("song", "primary", "");
        pick("song", "secondary", "ace-step-4b");
        same("the song planner asks the catalog", first("song").endsWith("4b"), LocalSong.planner(c).file().contains("4B"));
        fresh();

        // A connected provider leads exactly what it can do (owner, Dec 13): this one makes pictures but no
        // songs or sounds, so the phone's best model leads those.
        here("sound", "stable-audio-small", true);
        for (String job : List.of("chat", "agent", "route", "translate", "picture")) same("online leads " + job, "online", first(job));
        same("songs stay here", false, first("song").equals("online") || first("song").isEmpty());
        same("sounds stay here", "stable-audio-small", first("sound"));
        // One that makes no pictures leaves them to the phone and still leads the rest.
        c.getSharedPreferences("FlutterSharedPreferences", 0).edit().putString("flutter.haley_online_pictures", "");
        same("no pictures there", HaleyModelCatalog.recommended(c, "picture"), first("picture"));
        same("still first for conversation", "online", first("chat"));
        online(true);
        // A service that does make songs leads them, and nothing it cannot do.
        c.getSharedPreferences("FlutterSharedPreferences", 0).edit().putString("flutter.haley_online_songs", "A song service");
        same("online songs", "online", first("song"));
        same("the phone's planner stands in", true, HaleyModelCatalog.firstHere(c, "song").startsWith("ace-step"));
        same("still no online sounds", "stable-audio-small", first("sound"));
        c.getSharedPreferences("FlutterSharedPreferences", 0).edit().remove("flutter.haley_online_songs");
        // The owner's offline pick leads its own job only.
        pick("picture", "primary", "flux2-klein");
        same("offline pictures by choice", "flux2-klein", first("picture"));
        same("the rest unchanged", "online", first("chat"));
        fresh();

        // Translation: the online model leads, the phone's translator is next.
        here("translate", "m2m100", true);
        same("translation", "online* m2m100* -", places("translate"));

        // A re-run says what changes, clears the picks, and can be taken back exactly.
        pick("chat", "primary", "gemma");
        pick("chat", "fallback", "nemotron");
        Map<String, String> plan = HaleyModelCatalog.rerunPlan(c).get(0);
        same("plan", Map.of("job", "chat", "from", "Gemma 4 E4B", "to", "Online: Grok"), plan);
        same("only what was chosen", 1, HaleyModelCatalog.rerunPlan(c).size());
        Map<String, String> was = HaleyModelCatalog.picks(c);
        same("cleared", true, HaleyModelCatalog.clearPicks(c));
        same("automatic", "online", first("chat"));
        same("put back", true, HaleyModelCatalog.putBackCleared(c));
        same("exactly", was, HaleyModelCatalog.picks(c));
        same("only once", false, HaleyModelCatalog.putBackCleared(c));
        HaleyModelCatalog.clearPicks(c);
        pick("chat", "primary", "nemotron");
        same("not over a newer choice", false, HaleyModelCatalog.putBackCleared(c));
    }
}
