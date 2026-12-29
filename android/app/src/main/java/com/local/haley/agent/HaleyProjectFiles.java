package com.local.haley.agent;

import java.io.File;
import java.io.IOException;
import java.nio.file.Files;

/** Restricts preview to one ordinary project folder and its ordinary visible files. */
final class HaleyProjectFiles {
    static File project(File shared, File own, String id, String location) {
        if (id == null || !id.matches("[A-Za-z0-9][A-Za-z0-9 _.-]{0,120}") || id.contains("..")) return null;
        if ("code-shared".equals(location)) return child(shared, id);
        if ("code-private".equals(location)) return child(own, id);
        if (location != null) return null;
        // Old cards did not say which storage. Never choose between duplicate names.
        if (entryExists(shared, id) && entryExists(own, id)) return null;
        File a = child(shared, id), b = child(own, id);
        return a == null ? b : b == null ? a : null;
    }
    private static boolean entryExists(File base, String id) {
        try {
            return base != null && Files.exists(new File(base, id).toPath(), java.nio.file.LinkOption.NOFOLLOW_LINKS);
        } catch (RuntimeException denied) { return true; }
    }

    private static File child(File base, String id) {
        try {
            if (base == null || Files.isSymbolicLink(base.toPath())) return null;
            File parent = base.getCanonicalFile();
            File candidate = new File(parent, id);
            if (Files.isSymbolicLink(candidate.toPath()) || !candidate.isDirectory()
                    || !parent.equals(candidate.getCanonicalFile().getParentFile())) return null;
            return asset(candidate, "/index.html") == null ? null : candidate;
        } catch (IOException | RuntimeException denied) { return null; }
    }
    static File asset(File root, String path) {
        if (root == null || path == null || path.length() > 500 || !path.startsWith("/")) return null;
        if (path.equals("/")) path = "/index.html";
        try {
            File current = root;
            for (String part : path.substring(1).split("/", -1)) {
                if (part.isEmpty() || part.startsWith(".") || part.contains("\\") || part.contains(":")
                        || part.indexOf('\0') != -1) return null;
                current = new File(current, part);
                if (Files.isSymbolicLink(current.toPath())) return null;
            }
            if (!current.isFile() || current.length() > 32 * 1024 * 1024L) return null;
            String inside = root.getCanonicalPath() + File.separator;
            File exact = current.getCanonicalFile();
            return exact.getPath().startsWith(inside) ? exact : null;
        } catch (IOException | RuntimeException denied) { return null; }
    }
    private HaleyProjectFiles() {}
}
