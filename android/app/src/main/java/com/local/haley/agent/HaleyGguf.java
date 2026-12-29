package com.local.haley.agent;

import java.io.EOFException;
import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.util.Set;

/**
 * Reads what a GGUF model file says about itself, from its first part only, and decides which of
 * Haley's jobs it can do. One rule for every way a model comes in: a search, a link, or a file on
 * the phone (owner, Dec 12: "there's no add new model").
 */
final class HaleyGguf {
    private HaleyGguf() {}

    /** [kind] is the family, [template] how it wants a conversation written. */
    record Facts(String kind, String name, String template, boolean listens, long parts) {}

    /** Families the chat engine in this app can load. */
    private static final Set<String> KINDS = Set.of("llama", "mistral3", "qwen2", "qwen2moe", "qwen3", "qwen3moe", "qwen3next", "qwen35",
            "gemma4", "phi3", "smollm3", "granite", "granitehybrid", "olmo2", "ernie4_5", "hunyuan-dense", "lfm2", "nemotron", "nemotron_h", "falcon-h1", "minicpm3");

    /** How to write a conversation for it, or null when Haley does not know its way. */
    static ChatModel.Format format(String template) {
        if (template == null) return null;
        if (template.contains("<|turn>")) return ChatModel.Format.GEMMA4;
        // A model that thinks out loud first is told its thinking is done, so only the answer is said.
        if (template.contains("<|im_start|>")) return template.contains("</think>") ? ChatModel.Format.CHATML_DIRECT : ChatModel.Format.CHATML;
        if (template.contains("<|start_header_id|>")) return ChatModel.Format.LLAMA3;
        return null;
    }

    /** "" when it can do conversation, tools and the router, otherwise why not, in the owner's words. */
    static String cannot(Facts f) {
        if (f.parts > 1) return "It comes in several parts. Haley needs one that is a single file.";
        if (f.listens) return "It compares texts. It does not write answers.";
        if (!KINDS.contains(f.kind)) return "Haley's engine cannot run this kind of model" + (f.kind.isEmpty() ? "." : " (" + f.kind + ").");
        if (format(f.template) == null) return "It does not say how to hold a conversation in a way Haley knows.";
        return "";
    }

    static Facts read(InputStream in) throws IOException {
        if (number(in, 4) != 0x46554747L) throw new IOException("It is not a model file Haley can read.");
        long version = number(in, 4);
        if (version < 2 || version > 3) throw new IOException("It is an old kind of model file.");
        number(in, 8); // tensors
        long count = number(in, 8);
        String kind = "", name = "", template = null;
        boolean embeds = false;
        long parts = 1;
        for (long i = 0; i < Math.min(count, 4096); i++) {
            String key = text(in, 65_536);
            int type = (int) number(in, 4);
            if (key.equals("general.architecture") && type == 8) kind = text(in, 256);
            else if (key.equals("general.name") && type == 8) name = text(in, 4096);
            else if (key.equals("tokenizer.chat_template") && type == 8) template = text(in, 1 << 20);
            else if (key.equals("split.count") && type == 2) parts = number(in, 2);
            else {
                // 0 is "no pooling": a writing model. Anything else turns text into numbers for search.
                if (key.endsWith(".pooling_type") && type == 4) embeds = number(in, 4) != 0;
                else skip(in, type);
            }
        }
        return new Facts(kind, name, template, embeds, parts);
    }

    private static final int[] WIDTH = {1, 1, 2, 2, 4, 4, 4, 1, 0, 0, 8, 8, 8};

    private static void skip(InputStream in, int type) throws IOException {
        if (type == 8) { drop(in, number(in, 8)); return; }
        if (type != 9) { if (type < 0 || type >= WIDTH.length) throw new IOException("The model file is damaged."); drop(in, WIDTH[type]); return; }
        int of = (int) number(in, 4);
        long n = number(in, 8);
        if (n < 0 || n > 50_000_000 || of < 0 || of >= WIDTH.length || of == 9) throw new IOException("The model file is damaged.");
        if (of == 8) for (long i = 0; i < n; i++) drop(in, number(in, 8));
        else drop(in, n * WIDTH[of]);
    }

    private static void drop(InputStream in, long n) throws IOException {
        if (n < 0 || n > 400_000_000) throw new IOException("The model file is damaged.");
        while (n > 0) {
            long k = in.skip(n);
            if (k <= 0) { if (in.read() < 0) throw new EOFException("The model file ends too soon."); k = 1; }
            n -= k;
        }
    }

    private static long number(InputStream in, int bytes) throws IOException {
        long v = 0;
        for (int i = 0; i < bytes; i++) {
            int b = in.read();
            if (b < 0) throw new EOFException("The model file ends too soon.");
            v |= (long) b << (8 * i);
        }
        return v;
    }

    private static String text(InputStream in, int most) throws IOException {
        long n = number(in, 8);
        if (n < 0 || n > most) throw new IOException("The model file is damaged.");
        byte[] b = in.readNBytes((int) n);
        if (b.length != n) throw new EOFException("The model file ends too soon.");
        return new String(b, StandardCharsets.UTF_8);
    }
}
