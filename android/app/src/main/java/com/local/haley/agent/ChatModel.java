package com.local.haley.agent;

import android.content.Context;
import android.content.SharedPreferences;
import java.io.File;
import java.io.FileInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.security.MessageDigest;
import java.util.List;
import java.util.Locale;

/**
 * Which offline chat model Haley uses, and how its prompts are written.
 *
 * The bundled Qwen model ships inside the APK. Larger models cannot (Android rejects APKs over
 * the ZIP32 limit), so each lives in its own folder in Haley's app-specific storage:
 * Android/data/&lt;package&gt;/files/models/&lt;folder&gt;/. A model there is used only after its
 * size and SHA-256 match the published file; the check runs once and is remembered by size and
 * modification time. The first known model present wins; otherwise the bundled model is used.
 */
final class ChatModel {
    enum Format { CHATML, CHATML_DIRECT, LLAMA3, GEMMA4 }

    /** What the answer is for: agent steps (planning, tool calls) or conversation. */
    enum Role { AGENT, CHAT }

    /** A published model Haley accepts from its own folder. */
    record Known(String dir, String file, long size, String hash, Format format) {}

    /**
     * Nemotron 3.5 Bolt is tuned for agent and tool work, so agent steps prefer it; Gemma 4 (its base)
     * is the general chat model, so conversation prefers it. Either stands in for the other.
     */
    static final List<Known> KNOWN = List.of(
        new Known("models/nemotron-3.5-bolt-e4b", "Nemotron-3.5-Bolt-E4B-Q4_K_M.gguf", 6_180_446_624L,
            "813360d24b7a366bd376f6ad479d4064d33c00568a9ca69eee514832f31f6514", Format.GEMMA4),
        new Known("models/gemma-4-e4b", "gemma-4-E4B-it-Q4_0.gguf", 4_590_807_392L,
            "a555b900214b477d8880e7832e0b8925e139b0159640036b09fe472b6f2097f2", Format.GEMMA4));

    private ChatModel() {}

    static File fileOf(Context context, Known known) {
        File base = context.getExternalFilesDir(null);
        return base == null ? null : new File(new File(base, known.dir()), known.file());
    }

    private static File stampFile(Context context, Known known) {
        return stampFile(context, known.file());
    }

    /** Where the "already hashed" mark for a model file lives (shared with HaleyModelVault). */
    static File stampFile(Context context, String file) {
        return new File(context.getNoBackupFilesDir(), file + ".verified");
    }

    static String stampFor(File model) {
        return model.length() + ":" + model.lastModified();
    }

    /** Marks [model] as hashed and matching, so the first chat does not hash it again. */
    static void writeStamp(Context context, String file, File model) throws IOException {
        Files.write(stampFile(context, file).toPath(), stampFor(model).getBytes(StandardCharsets.UTF_8));
    }

    private static final long GIB = 1024L * 1024L * 1024L;

    /**
     * KNOWN in the order the role prefers on a phone with this much memory. Phones that report
     * 13 GiB or more keep a model per role. Smaller phones use one model for both roles so the
     * two never swap in and out: Nemotron when it fits (9 GiB or more), otherwise the smaller Gemma.
     * Whichever is preferred, a missing file still falls back to the other.
     */
    static List<Known> order(Role role, long totalBytes) {
        List<Known> gemmaFirst = List.of(KNOWN.get(1), KNOWN.get(0));
        if (totalBytes >= 13 * GIB) return role == Role.CHAT ? gemmaFirst : KNOWN;
        return totalBytes >= 9 * GIB ? KNOWN : gemmaFirst;
    }

    static long totalMemory(Context context) {
        try {
            android.app.ActivityManager manager = context.getSystemService(android.app.ActivityManager.class);
            android.app.ActivityManager.MemoryInfo info = new android.app.ActivityManager.MemoryInfo();
            manager.getMemoryInfo(info);
            return info.totalMem;
        } catch (RuntimeException e) {
            return Long.MAX_VALUE; // unknown: keep the per-role choice
        }
    }

    static final String AUTO = "auto";

    /** Short spoken id of a known model: "nemotron" or "gemma". */
    static String idOf(Known known) {
        if (known.dir().startsWith("models/" + HaleyOwnModels.MARK)) return known.dir().substring("models/".length());
        return known.dir().contains("nemotron") ? "nemotron" : "gemma";
    }

    static boolean knownId(String id) {
        for (Known k : KNOWN) if (idOf(k).equals(id)) return true;
        return false;
    }

    /** The phone's chat model the owner put in a place under Conversation ("auto" when none). */
    static String preferred(Context context) {
        for (String slot : HaleyModelCatalog.SLOTS) {
            String id = HaleyModelCatalog.pick(context, HaleyModelCatalog.CHAT, slot);
            if (knownId(id)) return id;
        }
        return AUTO;
    }

    /** "Use Gemma": the same places as Model selection, so the newest choice always wins. "auto" makes Conversation automatic. */
    static void setPreferred(Context context, String id) {
        String job = HaleyModelCatalog.CHAT;
        if (!knownId(id)) {
            for (String slot : HaleyModelCatalog.SLOTS) HaleyModelCatalog.setPick(context, job, slot, "");
            return;
        }
        // The others move down one, as Change on the page does: none of the owner's places is written over.
        java.util.LinkedHashSet<String> line = new java.util.LinkedHashSet<>();
        line.add(id);
        String led = HaleyModelCatalog.pick(context, job, HaleyModelCatalog.SLOTS[0]);
        line.add(led.isEmpty() ? HaleyModelCatalog.first(context, job) : led);
        for (String slot : HaleyModelCatalog.SLOTS) line.add(HaleyModelCatalog.pick(context, job, slot));
        line.remove("");
        int at = 0;
        for (String m : line) if (at < HaleyModelCatalog.SLOTS.length) HaleyModelCatalog.setPick(context, job, HaleyModelCatalog.SLOTS[at++], m);
    }

    /**
     * The separate chat choice older versions kept, which the model screen did not show, becomes a
     * place, once. It chose between the phone's models only, so an online Primary stays before it.
     */
    static void moveOldChoice(Context context) {
        SharedPreferences old = context.getApplicationContext().getSharedPreferences("haley_chat_model", Context.MODE_PRIVATE);
        String id = old.getString("preferred", AUTO);
        if (!old.contains("preferred")) return;
        old.edit().remove("preferred").apply();
        if (!knownId(id)) return;
        String job = HaleyModelCatalog.CHAT, first = HaleyModelCatalog.first(context, job);
        if (!HaleyModelCatalog.ONLINE.equals(first)) { setPreferred(context, id); return; }
        HaleyModelCatalog.setPick(context, job, "secondary", id);
    }

    /** Cheap check, no hashing: the first model the role prefers that is present with its published size.
     * The owner's Primary, Secondary and Fallback for this job (Model selection) come first; a missing file still falls back. */
    static Known present(Context context, Role role) {
        List<Known> order = new java.util.ArrayList<>(order(role, totalMemory(context)));
        String job = role == Role.CHAT ? HaleyModelCatalog.CHAT : HaleyModelCatalog.AGENT;
        List<HaleyOwnModels.Own> added = HaleyOwnModels.all(context);
        List<String> ids = new java.util.ArrayList<>();
        for (HaleyModelCatalog.Entry e : HaleyModelCatalog.order(context, job)) ids.add(e.id);
        // A model the owner added answers only where they picked it.
        for (HaleyOwnModels.Own o : added) if (ids.contains(o.id())) order.add(o.known());
        order.sort((a, b) -> Integer.compare(
            ids.contains(idOf(a)) ? ids.indexOf(idOf(a)) : 99, ids.contains(idOf(b)) ? ids.indexOf(idOf(b)) : 99));
        order.removeIf(k -> !HaleyFit.blocked(context, job, idOf(k)).isEmpty());
        for (Known known : order) {
            File model = fileOf(context, known);
            if (model != null && model.isFile() && model.length() == known.size()) return known;
        }
        return null;
    }

    /** The prompt format of the model the next answer will use. */
    static Format format(Context context, Role role) {
        Known known = present(context, role);
        return known == null ? Format.CHATML : known.format();
    }

    /**
     * Returns the verified model file, or null to use the bundled model. Hashes the file the first
     * time (or after it changes); a file that fails is renamed aside so it is never used or
     * mistaken for a valid model again.
     */
    static File verifiedOwn(Context context, Role role, java.util.function.IntConsumer progress) throws IOException {
        Known known = present(context, role);
        if (known == null) return null;
        File model = fileOf(context, known);
        File stamp = stampFile(context, known);
        String expected = stampFor(model);
        if (stamp.isFile() && expected.equals(new String(Files.readAllBytes(stamp.toPath()), StandardCharsets.UTF_8))) {
            return model;
        }
        String actual = sha256(model, progress);
        if (!known.hash().equals(actual)) {
            File aside = new File(model.getParentFile(), known.file() + ".rejected");
            if (!model.renameTo(aside)) model.delete();
            stamp.delete();
            return verifiedOwn(context, role, progress);
        }
        Files.write(stamp.toPath(), expected.getBytes(StandardCharsets.UTF_8));
        return model;
    }

    static String sha256(File file, java.util.function.IntConsumer progress) throws IOException {
        try (InputStream in = new FileInputStream(file)) {
            MessageDigest digest = MessageDigest.getInstance("SHA-256");
            byte[] buf = new byte[4 * 1024 * 1024];
            long total = 0, size = Math.max(1, file.length());
            int previous = -1;
            for (int n; (n = in.read(buf)) != -1; ) {
                digest.update(buf, 0, n);
                total += n;
                int percent = (int) (total * 100 / size);
                if (progress != null && percent != previous && percent % 5 == 0) {
                    progress.accept(percent);
                    previous = percent;
                }
            }
            StringBuilder hex = new StringBuilder();
            for (byte b : digest.digest()) hex.append(String.format(Locale.ROOT, "%02x", b & 255));
            return hex.toString();
        } catch (java.security.NoSuchAlgorithmException e) {
            throw new IOException(e);
        }
    }

    /** Neutralises the turn markers of both formats inside untrusted text. */
    static String escape(String text) {
        return text.replace("<|", "< |").replace("|>", "| >")
            .replace("<bos>", "< bos>").replace("<eos>", "< eos>");
    }

    /**
     * Writes a conversation in the model's own turn format, ending with an open assistant turn.
     * Each entry is {role, text}; role is system, user or assistant. Text must already be escaped.
     */
    static String render(Format format, List<String[]> turns) {
        // Gemma 4 needs its <bos> token first; the native tokenizer adds no special tokens itself.
        StringBuilder prompt = new StringBuilder(format == Format.GEMMA4 ? "<bos>" : format == Format.LLAMA3 ? "<|begin_of_text|>" : "");
        for (String[] turn : turns) {
            if (format == Format.GEMMA4) {
                String role = "assistant".equals(turn[0]) ? "model" : turn[0];
                prompt.append("<|turn>").append(role).append('\n').append(turn[1]).append("<turn|>\n");
            } else if (format == Format.LLAMA3) {
                prompt.append("<|start_header_id|>").append(turn[0]).append("<|end_header_id|>\n\n").append(turn[1]).append("<|eot_id|>");
            } else {
                prompt.append("<|im_start|>").append(turn[0]).append('\n').append(turn[1]).append("<|im_end|>\n");
            }
        }
        return prompt.append(switch (format) {
            case GEMMA4 -> "<|turn>model\n";
            case LLAMA3 -> "<|start_header_id|>assistant<|end_header_id|>\n\n";
            case CHATML -> "<|im_start|>assistant\n";
            case CHATML_DIRECT -> "<|im_start|>assistant\n<think>\n\n</think>\n\n";
        }).toString();
    }
}
