package com.local.haley.agent;

import com.local.haley.agent.export.GeneratedImageCatalog;
import java.io.IOException;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.Arrays;

public final class HaleyAudioIntakeTest {
    public static void main(String[] args) throws Exception {
        Path out = Path.of(args[0]);
        Files.createDirectory(out);
        var catalog = new GeneratedImageCatalog(out.toFile());
        byte[] wav = ByteBuffer.allocate(48).order(ByteOrder.LITTLE_ENDIAN)
                .put(ascii("RIFF")).putInt(40).put(ascii("WAVEfmt ")).putInt(16)
                .putShort((short) 1).putShort((short) 1).putInt(16000).putInt(32000)
                .putShort((short) 2).putShort((short) 16)
                .put(ascii("data")).putInt(4).putShort((short) 10).putShort((short) 20).array();
        long now = 1797182400000L;
        int[] filed = {0};
        GeneratedImageCatalog.onMade = () -> filed[0]++;
        try {
            var kept = HaleyAudioIntake.keep(catalog, wav, "Quiet Guitar", false, now, "song");
            String id = (String) kept.get("id");
            assert id != null && !kept.containsKey("preview");
            assert kept.get("version").equals(catalog.current(id).contentVersion);
            assert Arrays.equals(Files.readAllBytes(out.resolve(id + ".wav")), wav);
            assert catalog.list(10).size() == 1;
            assert filed[0] == 1;
            assert kept.get("audioKind").equals("song");
            assert catalog.audioKind(id, "stale").isEmpty();
            assert catalog.rename(id, "Sound effect in the title");
            var reopened = new GeneratedImageCatalog(out.toFile());
            assert reopened.audioKind(id, (String) kept.get("version")).equals("song");
            var local = HaleyAudioIntake.keep(catalog, wav, "Local audio", true, now + 1, "sound");
            assert local.get("audioKind").equals("sound");
            assert Arrays.equals((byte[]) local.get("preview"), wav);
            assert catalog.list(10).size() == 2 && filed[0] == 2;
            try {
                HaleyAudioIntake.keep(catalog, Arrays.copyOf(wav, 45), "Truncated", false, now + 2);
                throw new AssertionError("Truncated audio was accepted");
            } catch (IOException expected) {
                assert catalog.list(10).size() == 2 && filed[0] == 2;
            }
            var legacy = HaleyAudioIntake.keep(catalog, wav, "A song by title only", false, now + 3);
            assert catalog.audioKind((String) legacy.get("id"), (String) legacy.get("version")).isEmpty();
            var invalid = HaleyAudioIntake.keep(catalog, wav, "Bad kind", false, now + 4, "unknown\nsong");
            assert invalid.get("audioKind").equals("");
        } finally {
            GeneratedImageCatalog.onMade = () -> {};
        }
        System.out.println("PASS: shared audio intake, local preview, and rejected truncated WAV");
    }

    private static byte[] ascii(String s) { return s.getBytes(StandardCharsets.US_ASCII); }
}
