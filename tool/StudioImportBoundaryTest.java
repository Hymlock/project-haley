package com.privateagent.private_agent;
import java.nio.file.Files;
import java.nio.file.Path;
public final class StudioImportBoundaryTest {
    public static void main(String[] args) throws Exception {
        Path test = Path.of(args[0]).toRealPath();
        Path root = Files.createTempDirectory(test, "studio-boundary-");
        Path established = root.resolve("existing.m4a");
        try {
            Files.writeString(established, "keep");
            if (StudioImportBoundary.target(root.toFile(), root.resolve("song_123.mp3").toString()) == null)
                throw new AssertionError("fresh studio child should work");
            if (StudioImportBoundary.target(root.toFile(), established.toString()) != null ||
                StudioImportBoundary.target(root.toFile(), test.resolve("outside.wav").toString()) != null ||
                StudioImportBoundary.target(root.toFile(), "relative.wav") != null ||
                StudioImportBoundary.target(root.toFile(), root.resolve("nested").resolve("song.mp3").toString()) != null)
                throw new AssertionError("only a new, direct Studio child is allowed");
            if (!"keep".equals(Files.readString(established))) throw new AssertionError("prior item changed");
        } finally {
            Files.deleteIfExists(established);
            Files.deleteIfExists(root);
        }
    }
}
