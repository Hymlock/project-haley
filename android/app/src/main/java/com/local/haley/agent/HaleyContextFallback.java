package com.local.haley.agent;

import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.List;

/** Packs structured conversational turns for the legacy 1024-token engine.
 * The estimate limits only optional material; the native tokenizer has the final say. */
final class HaleyContextFallback {
    static final int WINDOW = 1024;
    private static final int OPTIONAL_PROMPT_BYTES = (WINDOW - 256) * 3;

    private HaleyContextFallback() {}

    static String initial(ChatModel.Format format, List<String[]> turns) {
        return render(format, turns, "", "");
    }

    static String continuation(ChatModel.Format format, List<String[]> turns,
                               String continuationInstruction, String answerSoFar) {
        return render(format, turns, continuationInstruction, answerSoFar);
    }

    private static int bytes(String text) {
        return text.getBytes(StandardCharsets.UTF_8).length;
    }

    private static String render(ChatModel.Format format, List<String[]> turns,
                                 String instruction, String answerSoFar) {
        if (turns.isEmpty() || !"user".equals(turns.get(turns.size() - 1)[0])) {
            throw new IllegalArgumentException("a user turn is required");
        }
        final int end = turns.size() - 1;
        final boolean system = "system".equals(turns.get(0)[0]);
        final List<String[]> result = new ArrayList<>();
        if (system || !instruction.isEmpty()) {
            final String original = system ? turns.get(0)[1] : "";
            result.add(new String[]{"system", instruction.isEmpty()
                    ? original : original + " " + instruction});
        }
        result.add(turns.get(end)); // never shorten or paraphrase the current input
        if (answerSoFar.isEmpty()) {
            // Keep a suffix of complete exchanges, not half a question/reply.
            int first = system ? 1 : 0;
            for (int i = end - 2; i >= first; i -= 2) {
                if (!"user".equals(turns.get(i)[0]) || !"assistant".equals(turns.get(i + 1)[0])) break;
                int slot = system || !instruction.isEmpty() ? 1 : 0;
                result.add(slot, turns.get(i));
                result.add(slot + 1, turns.get(i + 1));
                if (bytes(ChatModel.render(format, result)) > OPTIONAL_PROMPT_BYTES) {
                    result.remove(slot + 1);
                    result.remove(slot);
                    break;
                }
            }
        }
        final String prompt = ChatModel.render(format, result);
        int left = Math.max(0, OPTIONAL_PROMPT_BYTES - bytes(prompt));
        // Continue from a whole Unicode code-point tail. Preserve the generated reply in
        // the job; only the assistant prefix passed into this one inference is shortened.
        int start = answerSoFar.length();
        while (start > 0 && left > 0) {
            final int cp = answerSoFar.codePointBefore(start);
            final int n = cp < 0x80 ? 1 : cp < 0x800 ? 2 : cp < 0x10000 ? 3 : 4;
            if (n > left) break;
            left -= n;
            start -= Character.charCount(cp);
        }
        return prompt + ChatModel.escape(answerSoFar.substring(start));
    }
}
