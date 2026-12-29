package com.local.haley.agent.reader;

import java.util.List;

/** Host fixture for the preview's bounded row/column parser. */
public final class HaleyCardDocumentPreviewCsvTest {
    public static void main(String[] args) {
        check(HaleyCardDocumentPreview.csv("a,b\r\n1,\"a,b\"\n2,\"hi\"\"there\"", ',', true)
                .equals(List.of(List.of("a","b"), List.of("1","a,b"), List.of("2","hi\"there"))));
        check(HaleyCardDocumentPreview.csv("a,b\n1,2\npartial,", ',', false)
                .equals(List.of(List.of("a","b"), List.of("1","2"))));
        check(HaleyCardDocumentPreview.csv("a\t\"b\nc\"\n", '\t', true)
                .equals(List.of(List.of("a","b\nc"))));
        check(HaleyCardDocumentPreview.csv("1,2,3,4,5,6,7\n".repeat(20), ',', true).size() == 8);
        check(HaleyCardDocumentPreview.csv("1,2,3,4,5,6,7", ',', true).get(0).size() == 6);
        check(HaleyCardDocumentPreview.csv("a," + "x".repeat(300), ',', true).get(0).get(1).length() == 180);
        System.out.println("HaleyCardDocumentPreview CSV fixtures passed");
    }
    private static void check(boolean yes) { if (!yes) throw new AssertionError("Preview fixture failed"); }
}
