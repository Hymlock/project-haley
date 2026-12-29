package com.local.haley.agent;

import android.content.Context;
import java.io.File;
import java.io.IOException;
import java.util.HashMap;
import java.util.HashSet;
import java.util.Map;
import java.util.Set;
import java.util.zip.ZipEntry;
import java.util.zip.ZipFile;

/**
 * The one place Haley's engines (native libraries) are loaded and asked about. The download for
 * 32-bit phones carries fewer of them, so a missing engine is a normal answer here, in plain
 * words, and never a crash.
 */
final class HaleyEngines {
    private HaleyEngines() {}

    static final String MISSING = "That engine is not in this phone's download of Haley.";
    /** The offline translator: its native part is shared, so its own class says whether it is here. */
    static final String TRANSLATOR = "com.local.haley.agent.HaleyTranslator";
    private static final Map<String, Boolean> TRIED = new HashMap<>();
    private static volatile Set<String> packed;

    /** Loads [name] once. False when it is not in this download or this phone cannot load it. */
    static boolean load(String name) {
        synchronized (TRIED) {
            Boolean known = TRIED.get(name);
            if (known != null) return known;
            boolean ok;
            try {
                System.loadLibrary(name);
                ok = true;
            } catch (LinkageError | SecurityException unavailable) {
                ok = false;
            }
            TRIED.put(name, ok);
            return ok;
        }
    }

    static void need(String name) throws IOException {
        if (!load(name)) throw new IOException(MISSING);
    }

    /** Whether this download carries [name], without loading it. Unknown counts as yes. */
    static boolean has(Context c, String name) {
        if (TRANSLATOR.equals(name)) {
            try {
                Class.forName(TRANSLATOR, false, HaleyEngines.class.getClassLoader());
                return true;
            } catch (ClassNotFoundException | LinkageError notPacked) {
                return false;
            }
        }
        Set<String> all = packed;
        if (all == null) packed = all = packedIn(c);
        return all.isEmpty() || all.contains("lib" + name + ".so");
    }

    private static Set<String> packedIn(Context c) {
        Set<String> out = new HashSet<>();
        android.content.pm.ApplicationInfo app = c.getApplicationInfo();
        // Libraries are read straight from the package, so the folder may be empty; a split
        // download keeps them in a second package.
        String[] unpacked = app.nativeLibraryDir == null ? null : new File(app.nativeLibraryDir).list();
        if (unpacked != null) java.util.Collections.addAll(out, unpacked);
        java.util.List<String> packages = new java.util.ArrayList<>();
        if (app.sourceDir != null) packages.add(app.sourceDir);
        if (app.splitSourceDirs != null) java.util.Collections.addAll(packages, app.splitSourceDirs);
        for (String path : packages) {
            try (ZipFile zip = new ZipFile(path)) {
                for (java.util.Enumeration<? extends ZipEntry> e = zip.entries(); e.hasMoreElements(); ) {
                    String name = e.nextElement().getName();
                    if (name.startsWith("lib/") && name.endsWith(".so")) out.add(name.substring(name.lastIndexOf('/') + 1));
                }
            } catch (IOException unreadable) {
                return new HashSet<>();
            }
        }
        return out;
    }
}
