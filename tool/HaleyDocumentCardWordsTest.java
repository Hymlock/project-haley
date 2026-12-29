package com.local.haley.agent;
final class HaleyDocumentCardWordsTest {
    static void check(HaleyDocumentCardWords.Action expected, String... words) {
        for (String said : words) {
            if (HaleyDocumentCardWords.parse(said) != expected) throw new AssertionError("Unexpected route: " + said);
        }
    }
    public static void main(String[] args) {
        check(HaleyDocumentCardWords.Action.READ, "Read this document", "Haley, read the current PDF aloud");
        check(HaleyDocumentCardWords.Action.SUMMARY, "Could you summarise this document card, please?", "give me a short summary of that file");
        check(HaleyDocumentCardWords.Action.CHART, "make me a chart from this document");
        check(HaleyDocumentCardWords.Action.NONE, "find a document", "summarize the tax document", "read this document and email it", "don't read this document");
    }
}
