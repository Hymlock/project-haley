package com.privateagent.private_agent;

import java.io.File;
import java.io.IOException;
import java.nio.file.Files;

/** The media channel may only create a new direct child of the app-private Studio folder. */
final class StudioImportBoundary {
    private StudioImportBoundary() {}

    static File target(File root, String destination) throws IOException {
        if (destination.length() > 512) return null;
        File candidate = new File(destination);
        if (!candidate.isAbsolute() || !candidate.getName().matches("[A-Za-z0-9_-]+\\.[A-Za-z0-9]{1,10}"))
            return null;
        if (Files.isSymbolicLink(root.toPath()) || Files.isSymbolicLink(root.getParentFile().toPath()))
            return null;
        File canonicalRoot = root.getCanonicalFile();
        File parent = candidate.getParentFile();
        if (!(root.getAbsoluteFile().equals(parent) || canonicalRoot.equals(parent))
            || !canonicalRoot.equals(candidate.getCanonicalFile().getParentFile())
            || Files.isSymbolicLink(candidate.toPath()) || candidate.exists()) return null;
        return new File(canonicalRoot, candidate.getName());
    }
}
