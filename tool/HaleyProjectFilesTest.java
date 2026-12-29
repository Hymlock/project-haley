package com.local.haley.agent;
import java.io.File;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.Comparator;
public final class HaleyProjectFilesTest {
    private static void require(boolean ok, String what) { if (!ok) throw new AssertionError(what); }
    public static void main(String[] args) throws Exception {
        Path tmp = Files.createTempDirectory("haley-project-files");
        try {
            File shared = Files.createDirectory(tmp.resolve("shared")).toFile();
            File own = Files.createDirectory(tmp.resolve("own")).toFile();
            for (File root : new File[]{shared,own}) {
                Path item = Files.createDirectory(root.toPath().resolve("Test Site"));
                Files.writeString(item.resolve("index.html"), root.getName());
                Path assets = Files.createDirectory(item.resolve("assets"));
                Files.writeString(assets.resolve("styles.css"), "body{}");
                Files.writeString(item.resolve(".metadata"), "not public");
            }
            File privateProject = HaleyProjectFiles.project(shared, own, "Test Site", "code-private");
            require(privateProject != null && privateProject.getParentFile().equals(own.getCanonicalFile()), "exact private");
            require(HaleyProjectFiles.project(shared, own, "Test Site", null) == null, "legacy ambiguous");
            require(HaleyProjectFiles.project(shared, own, "Test Site", "unknown") == null, "unknown storage");
            require(HaleyProjectFiles.asset(privateProject, "/assets/styles.css") != null, "inside visible");
            require(HaleyProjectFiles.asset(privateProject, "/.metadata") == null, "private metadata");
            require(HaleyProjectFiles.asset(privateProject, "/styles.css") == null, "missing asset");
            require(HaleyProjectFiles.asset(privateProject, "/") != null, "main page");
        } finally {
            try (var walk = Files.walk(tmp)) {
                for (var path : walk.sorted(Comparator.reverseOrder()).toList()) Files.deleteIfExists(path);
            }
        }
    }
}
