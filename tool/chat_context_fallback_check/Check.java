package com.local.haley.agent;

import java.util.List;

public final class Check {
    private static void need(boolean value, String why) {
        if (!value) throw new AssertionError(why);
    }

    public static void main(String[] args) {
        final ChatModel.Format format = ChatModel.Format.GEMMA4;
        final String user = "Translate the beginning and the end: 日🙂끝";
        final List<String[]> turns = List.of(
            new String[]{"system", "Trusted instructions."},
            new String[]{"user", "stale " + "long ".repeat(1000)},
            new String[]{"assistant", "old response"},
            new String[]{"user", "recent question"},
            new String[]{"assistant", "recent response"},
            new String[]{"user", ChatModel.escape(user)});
        final String primary = ChatModel.render(format, turns);
        final String fallback = HaleyContextFallback.initial(format, turns);
        need(!primary.equals(fallback), "fallback repacks instead of sending primary input");
        need(!fallback.contains("old response") && !fallback.contains("stale"), "oversized whole exchange removed");
        need(fallback.contains("recent question") && fallback.contains("recent response"), "keep most recent whole exchange");
        need(fallback.contains("Trusted instructions.") && fallback.contains(user), "required content unchanged");
        final String longRequest = "本🙂".repeat(6000);
        final String required = HaleyContextFallback.initial(format,
                List.<String[]>of(new String[]{"user", longRequest}));
        need(required.contains(longRequest), "never clip the owner input even if the native engine must refuse");
        final String continuation = HaleyContextFallback.continuation(format, turns, "Keep going.",
                "oldprefix " + "🙂".repeat(900) + " latest-tail");
        need(continuation.contains(user) && continuation.contains("Keep going."), "continuation keeps the whole question");
        need(continuation.endsWith(" latest-tail") && !continuation.contains("oldprefix"), "recent answer tail only");
        need(!continuation.contains("\uFFFD") && continuation.codePoints().noneMatch(c -> c >= 0xD800 && c <= 0xDFFF),
                "no Unicode character split");
        System.out.println("PASS: eight production prompt-repack checks (no Android build)");
    }
}
