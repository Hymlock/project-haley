package com.privateagent.private_agent;

import java.io.File;
import java.lang.reflect.Method;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.Map;
import org.json.JSONObject;

/** Synthetic host check of the production authenticated backup header. */
final class BackupHeaderCheck {
    public static void main(String[] args) throws Exception {
        final File work = Files.createTempDirectory("haley-backup-header-").toFile();
        try {
            Class<?> type = Class.forName("com.privateagent.private_agent.HaleyBackupChannel");
            Object channel = type.getField("INSTANCE").get(null);
            Method export = type.getDeclaredMethod("export", File.class, String.class, Map.class);
            Method open = type.getDeclaredMethod("open", File.class, String.class);
            export.setAccessible(true);
            open.setAccessible(true);
            String pass = "synthetic-test-only";
            String shortPart = part(2, "synthetic short fact");
            String longPart = part(3, "🌱".repeat(2048));
            File old = save(export, channel, work, pass, shortPart);
            File newer = save(export, channel, work, pass, longPart);
            byte[] oldBytes = Files.readAllBytes(old.toPath());
            byte[] newBytes = Files.readAllBytes(newer.toPath());
            require(asciiHeader(oldBytes).equals("HALEYBK1"), "short-only backup remains readable by old versions");
            require(asciiHeader(newBytes).equals("HALEYBK2"), "legacy native reader cannot mistake long facts for BK1");
            require(openPart(open, channel, old, pass).equals(shortPart), "legacy bundle still opens");
            require(openPart(open, channel, newer, pass).equals(longPart), "4096 UTF-16-unit multilingual fixture round trips");
            newBytes[7] = '1';
            File downgraded = new File(work, "tampered.haleybackup");
            Files.write(downgraded.toPath(), newBytes);
            var rejected = (Map<?, ?>) open.invoke(channel, downgraded, pass);
            require("WRONG_PASSPHRASE".equals(rejected.get("status")) && !rejected.containsKey("parts"),
                    "relabeling the header breaks authentication");
            System.out.println("5 authenticated backup-format host checks passed");
        } finally {
            try (var files = Files.newDirectoryStream(work.toPath())) {
                for (var file : files) Files.delete(file);
            }
            Files.delete(work.toPath());
        }
    }

    private static String part(int schema, String value) throws Exception {
        JSONObject snap = new JSONObject().put("schema", schema).put("fixture", value);
        return new JSONObject().put("payload", snap.toString()).toString();
    }

    private static File save(Method export, Object channel, File work, String pass, String part) throws Exception {
        var made = (Map<?, ?>) export.invoke(channel, work, pass, Map.of("memory.json", part));
        require("OK".equals(made.get("status")), "export");
        return new File((String) made.get("path"));
    }

    private static String openPart(Method open, Object channel, File file, String pass) throws Exception {
        var got = (Map<?, ?>) open.invoke(channel, file, pass);
        require("OK".equals(got.get("status")), "open");
        return (String) ((Map<?, ?>) got.get("parts")).get("memory.json");
    }

    private static String asciiHeader(byte[] bytes) {
        return new String(bytes, 0, 8, StandardCharsets.US_ASCII);
    }

    private static void require(boolean pass, String message) {
        if (!pass) throw new AssertionError(message);
    }
}
