package com.local.haley.agent;

import java.io.File;
import java.io.IOException;
import java.nio.file.Files;
import java.util.Map;
import java.util.TreeSet;

/** A copy of her models is found by what is in it. Run with: java HaleyModelHandoffTest (after javac). */
public final class HaleyModelHandoffTest {
    private static void put(File root, String path, int size) throws IOException {
        File f = new File(root, path);
        f.getParentFile().mkdirs();
        Files.write(f.toPath(), new byte[size]);
    }

    public static void main(String[] a) throws IOException {
        File root = Files.createTempDirectory("handoff").toFile();
        Map<String, Map<String, Long>> known = Map.of("gemma", Map.of("g.gguf", 5L), "sdxs", Map.of("s.gguf", 7L));
        put(root, "Haley-models-backup/gemma/g.gguf", 5);
        put(root, "Haley-models-backup/holiday/w.onnx", 1); // beside hers, not hers: stays
        put(root, "Haley-models old/models/gemma/g.gguf", 5);
        put(root, "Haley-models old/models/sdxs/s.gguf", 7);
        put(root, "old phone/copy/gemma/g.gguf", 5);
        put(root, "old phone/copy/sdxs/s.gguf", 7);
        put(root, "old phone/copy/holiday/p.jpg", 3);
        put(root, "other app/gemma/g.gguf", 5);      // one folder alone is no copy of hers
        put(root, "half/gemma/g.gguf", 2);            // not the whole file
        put(root, "half/sdxs/s.gguf", 7);
        TreeSet<String> got = new TreeSet<>();
        for (HaleyModelHandoff.Take t : HaleyModelHandoff.find(root, known)) got.add(t.copy().getName() + "/" + t.folder().getName());
        String want = "[Haley-models-backup/gemma, copy/gemma, copy/sdxs, models/gemma, models/sdxs]";
        if (!got.toString().equals(want)) throw new AssertionError(got);
        spaced();
        whole();
        cutOff();
        System.out.println("HaleyModelHandoffTest passed");
    }

    private static void yes(boolean b, String what) { if (!b) throw new AssertionError(what); }

    /** "Haley models", with a space, is her folder too: the dictionary in it comes along. */
    private static void spaced() throws IOException {
        File root = Files.createTempDirectory("handoff").toFile();
        put(root, "Haley models/gemma/g.gguf", 5);
        put(root, "Haley models/dictionary/oewn.tsv", 4);
        put(root, "Haley models/Family/notes.txt", 4); // not hers: stays
        TreeSet<String> got = new TreeSet<>();
        for (HaleyModelHandoff.Take t : HaleyModelHandoff.find(root, Map.of("gemma", Map.of("g.gguf", 5L)))) got.add(t.folder().getName());
        yes(got.toString().equals("[dictionary, gemma]"), "spaced " + got);
    }

    /** Renamed or copied, the file arrives checked; a wrong one is refused and stays. */
    private static void whole() throws IOException {
        for (boolean rename : new boolean[] {true, false}) {
            File root = Files.createTempDirectory("handoff").toFile();
            put(root, "in/a.bin", 9);
            File from = new File(root, "in/a.bin"), to = new File(root, "hers/x/a.bin");
            String hash = HaleyModelHandoff.hash(from, at -> {});
            yes(HaleyModelHandoff.bringIn(from, to, hash, rename, 0, at -> {}) == rename, "renamed");
            yes(to.length() == 9 && from.exists() != rename, "arrived");
            // Hers already: the original may go only when it is the same; another file stays.
            if (rename) put(root, "in/a.bin", 9);
            yes(!HaleyModelHandoff.bringIn(from, to, hash, rename, 0, at -> {}) && from.exists(), "same one there");
            Files.write(from.toPath(), new byte[] {1, 2, 3, 4, 5, 6, 7, 8, 9});
            for (String want : new String[] {hash, ""}) {
                try { HaleyModelHandoff.bringIn(from, to, want, rename, 0, at -> {}); yes(false, "another file taken for hers"); }
                catch (IOException right) { yes(from.exists() && HaleyModelHandoff.hash(to, at -> {}).equals(hash), "both kept"); }
            }
            put(root, "in/b.bin", 9);
            File bad = new File(root, "in/b.bin"), there = new File(root, "hers/x/b.bin");
            try { HaleyModelHandoff.bringIn(bad, there, "0".repeat(64), rename, 0, at -> {}); yes(false, "wrong file taken"); }
            catch (IOException right) { yes(bad.exists() && !there.exists(), "wrong file left alone"); }
        }
    }

    /** Stopped halfway, or with no room: nothing in Haley, the original whole, no part left. */
    private static void cutOff() throws IOException {
        File root = Files.createTempDirectory("handoff").toFile();
        put(root, "in/big.bin", 9 << 20);
        File from = new File(root, "in/big.bin"), to = new File(root, "hers/x/big.bin");
        int[] calls = {0};
        try {
            HaleyModelHandoff.bringIn(from, to, "", false, 0, at -> { if (++calls[0] == 5) throw new IOException("stopped"); });
            yes(false, "not stopped");
        } catch (IOException stopped) {
            yes(calls[0] == 5 && from.length() == 9 << 20 && !to.exists(), "cut off");
            yes(new File(root, "hers/x").list().length == 0, "no part left");
        }
        try { HaleyModelHandoff.bringIn(from, to, "", false, Long.MAX_VALUE / 2, at -> {}); yes(false, "no room"); }
        catch (IOException full) { yes(from.exists() && !to.exists(), "no room"); }
        put(root, "hers/x/big.bin" + HaleyModelHandoff.PART, 3); // the phone went off in the middle
        put(root, "hers/x/mine.partial", 3);
        HaleyModelHandoff.sweep(to);
        yes(java.util.Arrays.equals(new File(root, "hers/x").list(), new String[] {"mine.partial"}), "swept only her own");
        // Replaced while she was reading it: it stays, and nothing arrives.
        put(root, "in/deep/c.bin", 9);
        File moving = new File(root, "in/deep/c.bin"), gets = new File(root, "hers/y/c.bin");
        for (boolean rename : new boolean[] {true, false}) {
            put(root, "in/deep/c.bin", 9);
            try { HaleyModelHandoff.bringIn(moving, gets, "", rename, 0, at -> put(root, "in/deep/c.bin", 12)); yes(false, "changed file taken"); }
            catch (IOException changed) { yes(moving.length() == 12 && !gets.exists(), "changed file left alone"); }
        }
        new File(root, "in/empty").mkdirs(); // not hers: stays
        yes(from.delete() && moving.delete(), "gone");
        HaleyModelHandoff.prune(moving, new File(root, "in"));
        yes(!new File(root, "in/deep").exists() && new File(root, "in/empty").exists(), "only her own folder goes");
        yes(new File(root, "in/empty").delete(), "emptied");
        HaleyModelHandoff.prune(from, new File(root, "in"));
        yes(!new File(root, "in").exists() && root.exists(), "and the copy once it is empty");
    }
}
