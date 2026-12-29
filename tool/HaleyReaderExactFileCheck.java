package com.local.haley.agent.reader;

public final class HaleyReaderExactFileCheck {
    public static void main(String[] args) {
        for (String text : new String[]{"read report.txt to me", "read report dot txt aloud"}) {
            var cmd = HaleyReaderCommands.parse(text, false, false);
            if (cmd == null || !cmd.title.equals("report.txt") || cmd.missingSourceReply() == null) {
                throw new AssertionError("explicit extension was lost: " + text);
            }
        }
        var explicit = new HaleyBookText.NameChoice<String>("report.txt");
        explicit.add("old-report.txt", "wrong");
        if (explicit.unique() != null) throw new AssertionError("picked a similar name");
        explicit.add("REPORT.TXT", "one");
        if (!"one".equals(explicit.unique())) throw new AssertionError("lost exact match");
        explicit.add("report.txt", "two");
        if (explicit.unique() != null || !explicit.ambiguous) throw new AssertionError("picked an arbitrary duplicate");
        var title = new HaleyBookText.NameChoice<String>("the hobbit");
        title.add("The Hobbit.epub", "book");
        if (!"book".equals(title.unique())) throw new AssertionError("ordinary book title stopped working");
        System.out.println("PASS: six named-reader checks");
    }
}
