package com.local.haley.agent;

import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.FileInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;

/** What an added model file says about itself, and whether Haley can use it. Run on the PC; a real file's start may be given. */
public final class HaleyGgufTest {
    private static void check(boolean ok, String what) { if (!ok) throw new AssertionError(what); }
    private static void n(ByteArrayOutputStream o, long v, int bytes) { for (int i = 0; i < bytes; i++) o.write((int) (v >> (8 * i))); }
    private static void s(ByteArrayOutputStream o, String t) { byte[] b = t.getBytes(StandardCharsets.UTF_8); n(o, b.length, 8); o.writeBytes(b); }

    private static HaleyGguf.Facts file(String kind, String template, int pooling, int parts) throws IOException {
        ByteArrayOutputStream o = new ByteArrayOutputStream();
        n(o, 0x46554747L, 4); n(o, 3, 4); n(o, 10, 8); n(o, 7, 8);
        s(o, "general.architecture"); n(o, 8, 4); s(o, kind);
        s(o, "general.name"); n(o, 8, 4); s(o, "A model");
        s(o, "x.block_count"); n(o, 4, 4); n(o, 36, 4);
        s(o, "tokenizer.ggml.tokens"); n(o, 9, 4); n(o, 8, 4); n(o, 2, 8); s(o, "a"); s(o, "bc");
        s(o, "x.pooling_type"); n(o, 4, 4); n(o, pooling, 4);
        s(o, "split.count"); n(o, 2, 4); n(o, parts, 2);
        s(o, "tokenizer.chat_template"); n(o, 8, 4); s(o, template);
        return HaleyGguf.read(new ByteArrayInputStream(o.toByteArray()));
    }

    public static void main(String[] a) throws Exception {
        HaleyGguf.Facts good = file("qwen3", "<|im_start|>{{ role }}", 0, 1);
        check(good.name().equals("A model") && HaleyGguf.cannot(good).isEmpty(), "a chat model");
        check(HaleyGguf.format("<|im_start|> ... </think>") == ChatModel.Format.CHATML_DIRECT, "a thinking model answers at once");
        check(HaleyGguf.format("<|start_header_id|>") == ChatModel.Format.LLAMA3, "Llama's way");
        check(HaleyGguf.cannot(file("qwen3", "<|im_start|>", 3, 1)).contains("compares texts"), "an embedding model");
        check(HaleyGguf.cannot(file("clip", "<|im_start|>", 0, 1)).contains("clip"), "a picture reader");
        check(HaleyGguf.cannot(file("llama", "[INST]", 0, 1)).contains("conversation"), "an unknown way of talking");
        check(HaleyGguf.cannot(file("llama", "<|im_start|>", 0, 3)).contains("parts"), "a split file");
        for (byte[] bad : new byte[][] {{}, "<html>not found".getBytes(StandardCharsets.UTF_8)}) {
            try { HaleyGguf.read(new ByteArrayInputStream(bad)); throw new AssertionError("read rubbish"); } catch (IOException expected) { }
        }
        check(ChatModel.render(ChatModel.Format.CHATML, java.util.List.<String[]>of(new String[] {"user", "hi"})).equals("<|im_start|>user\nhi<|im_end|>\n<|im_start|>assistant\n"), "unchanged");
        for (String f : a) try (InputStream in = new java.io.BufferedInputStream(new FileInputStream(f))) {
            HaleyGguf.Facts r = HaleyGguf.read(in);
            System.out.println(r.kind() + " | " + r.name() + " | " + HaleyGguf.format(r.template()) + " | " + (HaleyGguf.cannot(r).isEmpty() ? "can" : HaleyGguf.cannot(r)));
        }
        System.out.println("HaleyGgufTest passed");
    }
}
