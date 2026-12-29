package com.privateagent.private_agent;

import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.attribute.FileTime;
import java.util.HashMap;
import java.util.Map;
import javax.xml.parsers.DocumentBuilderFactory;
import org.w3c.dom.Element;

final class HaleyShareStageTest {
    private static void check(boolean condition, String reason) {
        if (!condition) throw new AssertionError(reason);
    }

    public static void main(String[] args) throws Exception {
        Path sandbox = Path.of(args[0]);
        Path cache = Files.createDirectory(sandbox.resolve("cache"));
        Path source = Files.writeString(sandbox.resolve("Example note.txt"), "synthetic sample");
        Path first = HaleyShareStage.copy(cache.toFile(), source.toFile(), (in, out) -> in.transferTo(out)).toPath();
        Path second = HaleyShareStage.copy(cache.toFile(), source.toFile(), (in, out) -> in.transferTo(out)).toPath();
        check(first.startsWith(cache.resolve("files-share")), "outside private share root");
        check(first.getFileName().equals(source.getFileName()), "display name changed");
        check(!first.equals(second), "reused URI target");
        check(Files.mismatch(source, first) == -1, "bytes changed");
        long before;
        try (var dirs = Files.list(first.getParent().getParent())) { before = dirs.count(); }
        try {
            HaleyShareStage.copy(cache.toFile(), source.toFile(), (in, out) -> {
                out.write(in.read());
                throw new IOException("interrupted");
            });
            throw new AssertionError("accepted interrupted copy");
        } catch (IOException expected) {
            check("interrupted".equals(expected.getMessage()), "unexpected failure");
        }
        try (var dirs = Files.list(first.getParent().getParent())) {
            check(dirs.count() == before, "left an incomplete staged file");
        }
        Files.setLastModifiedTime(first, FileTime.fromMillis(1));
        Path third = HaleyShareStage.copy(cache.toFile(), source.toFile(), (in, out) -> in.transferTo(out)).toPath();
        check(!Files.exists(first) && Files.exists(second) && Files.exists(third), "incorrect cache expiry");
        HaleyShareStage.discard(second.toFile());
        check(!Files.exists(second) && Files.readString(source).equals("synthetic sample"), "discard affected original");

        // A picture with no file of its own: a safe name inside the same folder.
        Path shown = HaleyShareStage.copy(cache.toFile(), "../a/b:c.png", new java.io.ByteArrayInputStream(new byte[] {1, 2})).toPath();
        check(shown.getParent().getParent().equals(third.getParent().getParent()) && shown.getFileName().toString().endsWith("b_c.png")
                && Files.size(shown) == 2, "picture copy escaped or changed");

        var config = DocumentBuilderFactory.newInstance();
        config.setFeature("http://apache.org/xml/features/disallow-doctype-decl", true);
        var root = config.newDocumentBuilder().parse(Path.of(args[1]).toFile()).getDocumentElement();
        check(root.getTagName().equals("paths"), "invalid path resource");
        var actual = new HashMap<String, String>();
        for (var element = root.getFirstChild(); element != null; element = element.getNextSibling()) {
            if (element instanceof Element e) {
                check(actual.put(e.getAttribute("name"), e.getTagName() + ":" + e.getAttribute("path")) == null,
                      "duplicate path name");
            }
        }
        check(actual.equals(Map.of("share", "cache-path:share/", "files_share", "cache-path:files-share/",
                "panel_capture", "cache-path:panel-capture/", "camera_snapshots", "cache-path:camera_snapshots/",
                "share_inbox", "files-path:share-inbox/")), "unexpected file-provider scopes");
        System.out.println("PASS: scoped roots, exact staged bytes/name, unique targets, interruption, expiry and cleanup.");
    }
}
