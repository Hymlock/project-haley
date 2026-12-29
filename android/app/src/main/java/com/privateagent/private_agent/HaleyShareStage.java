package com.privateagent.private_agent;

import java.io.File;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.nio.file.Files;
import java.nio.file.LinkOption;
import java.nio.file.Path;
import java.util.concurrent.TimeUnit;

/** Stages only the selected file, never a URI for the shared storage tree. */
final class HaleyShareStage {
    static final String DIRECTORY = "files-share";
    private HaleyShareStage() {}

    interface Transfer {
        void copy(InputStream in, OutputStream out) throws IOException;
    }

    static File copy(File cache, File source, Transfer transfer) throws IOException {
        Path input = source.toPath();
        if (!source.equals(source.getCanonicalFile()) ||
                !Files.isRegularFile(input, LinkOption.NOFOLLOW_LINKS)) {
            throw new IOException("Choose a readable file.");
        }
        long bytes = Files.size(input);
        var modified = Files.getLastModifiedTime(input, LinkOption.NOFOLLOW_LINKS);
        Path root = Files.createDirectories(cache.toPath().resolve(DIRECTORY));
        if (!Files.isDirectory(root, LinkOption.NOFOLLOW_LINKS)) {
            throw new IOException("Could not prepare the private share folder.");
        }
        prune(root, System.currentTimeMillis() - TimeUnit.HOURS.toMillis(24));
        if (bytes > root.toFile().getUsableSpace()) {
            throw new IOException("There isn't enough space to prepare this file for Android.");
        }
        Path request = Files.createTempDirectory(root, "item-");
        Path output = request.resolve(source.getName());
        boolean ready = false;
        try {
            try (InputStream in = Files.newInputStream(input, LinkOption.NOFOLLOW_LINKS);
                    OutputStream out = Files.newOutputStream(output, java.nio.file.StandardOpenOption.CREATE_NEW,
                            java.nio.file.StandardOpenOption.WRITE)) {
                transfer.copy(in, out);
            }
            if (Files.size(output) != bytes || !source.equals(source.getCanonicalFile()) ||
                    Files.size(input) != bytes ||
                    !Files.getLastModifiedTime(input, LinkOption.NOFOLLOW_LINKS).equals(modified)) {
                throw new IOException("The file changed while preparing it. Try again.");
            }
            ready = true;
            return output.toFile();
        } finally {
            if (!ready) discard(output.toFile());
        }
    }

    /** The same for a picture that is not a plain file: [name] is made safe, and a half copy is removed. */
    static File copy(File cache, String name, InputStream in) throws IOException {
        Path root = Files.createDirectories(cache.toPath().resolve(DIRECTORY));
        if (!Files.isDirectory(root, LinkOption.NOFOLLOW_LINKS)) {
            throw new IOException("Could not prepare the private share folder.");
        }
        prune(root, System.currentTimeMillis() - TimeUnit.HOURS.toMillis(24));
        String safe = name.replaceAll("[\\p{Cntrl}/\\\\:*?\"<>|]", "_").strip();
        if (safe.length() > 100) safe = safe.substring(safe.length() - 100);
        if (safe.isEmpty() || safe.startsWith(".")) safe = "picture" + safe;
        Path output = Files.createTempDirectory(root, "item-").resolve(safe);
        boolean ready = false;
        try {
            if (Files.copy(in, output) == 0) throw new IOException("Nothing to copy.");
            ready = true;
            return output.toFile();
        } finally {
            if (!ready) discard(output.toFile());
        }
    }

    static void discard(File staged) {
        try {
            Files.deleteIfExists(staged.toPath());
            Files.deleteIfExists(staged.getParentFile().toPath());
        } catch (IOException ignored) {
            // Cache eviction or the next stage can retry.
        }
    }

    private static void prune(Path root, long cutoff) {
        try (var requests = Files.newDirectoryStream(root, "item-*")) {
            for (Path request : requests) {
                if (!Files.isDirectory(request, LinkOption.NOFOLLOW_LINKS)) continue;
                try (var entries = Files.newDirectoryStream(request)) {
                    for (Path entry : entries) {
                        if (Files.isRegularFile(entry, LinkOption.NOFOLLOW_LINKS) &&
                            Files.getLastModifiedTime(entry, LinkOption.NOFOLLOW_LINKS).toMillis() < cutoff) {
                            Files.deleteIfExists(entry);
                        }
                    }
                } catch (IOException ignored) { }
                try { Files.delete(request); } catch (IOException ignored) { }
            }
        } catch (IOException ignored) { }
    }
}
