package com.local.haley.agent.reader;

import java.io.ByteArrayOutputStream;
import java.nio.charset.StandardCharsets;
import java.util.zip.ZipEntry;
import java.util.zip.ZipOutputStream;

public final class HaleyWorkbookSearchCheck {
    private static void add(ZipOutputStream zip, String path, String xml) throws Exception {
        zip.putNextEntry(new ZipEntry(path));
        zip.write(xml.getBytes(StandardCharsets.UTF_8));
        zip.closeEntry();
    }
    public static void main(String[] args) throws Exception {
        var bytes = new ByteArrayOutputStream();
        try (var zip = new ZipOutputStream(bytes)) {
            add(zip, "xl/sharedStrings.xml", "<sst><si><t>Silver oak</t></si></sst>");
            add(zip, "xl/worksheets/sheet1.xml", "<worksheet><sheetData><row>"
                    + "<c t='inlineStr'><is><t>Blue heron</t></is></c>"
                    + "<c><f>hidden_formula</f><v>999</v></c></row></sheetData></worksheet>");
        }
        String text = HaleyBookText.fromBytes("xlsx", bytes.toByteArray(), 512);
        if (!text.contains("Silver oak") || !text.contains("Blue heron") ||
                text.contains("hidden_formula") || text.contains("999")) throw new AssertionError("wrong workbook words");
        if (HaleyBookText.fromBytes("xlsx", bytes.toByteArray(), 5).length() != 5) throw new AssertionError("limit");
        System.out.println("PASS: workbook shared and inline cells, formula exclusion, character limit");
    }
}
