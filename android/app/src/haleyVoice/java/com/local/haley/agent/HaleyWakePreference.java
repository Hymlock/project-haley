package com.local.haley.agent;

import android.content.Context;
import android.util.AtomicFile;
import java.io.DataInputStream;
import java.io.DataOutputStream;
import java.io.File;
import java.io.FileNotFoundException;
import java.io.FileOutputStream;
import java.io.IOException;

/** The display label and detector tokens are a single private, atomic value. */
final class HaleyWakePreference {
    private static final int VERSION = 1;
    static final String DEFAULT = "Haley";
    private final AtomicFile file;
    private final Context assets;

    HaleyWakePreference(Context context) {
        file = new AtomicFile(new File(context.getNoBackupFilesDir(), "haley-wake-v1"));
        assets = context.getApplicationContext();
    }

    // An empty token string means the exact pinned default pronunciation set.
    synchronized HaleyWakeTokenizer.Candidate active() {
        try (DataInputStream input = new DataInputStream(file.openRead())) {
            if (input.readInt() != VERSION) return fallback();
            String label = input.readUTF();
            // The old default, saved before "Haley" alone became the default (owner, Dec 7).
            if ("hey haley".equalsIgnoreCase(label.trim())) return fallback();
            String pieces = input.readUTF();
            if (input.read() != -1) return fallback();
            HaleyWakeTokenizer.Candidate decoded = HaleyWakeTokenizer.prepare(assets, label);
            if (!decoded.label().equals(label) || !decoded.pieces().equals(pieces)) {
                return fallback();
            }
            return decoded;
        } catch (FileNotFoundException missing) {
            return fallback();
        } catch (IOException | RuntimeException invalid) {
            return fallback();
        }
    }

    /**
     * Invoke off the UI thread through the foreground, owner-initiated trial.
     * The detection is valid only for this exact candidate and is used once.
     */
    synchronized boolean activate(HaleyKeywordProbe probe, HaleyWakeTokenizer.Candidate candidate)
            throws IOException {
        if (probe == null || candidate == null ||
                !probe.consumeMatchFor(candidate)) return false;
        HaleyWakeTokenizer.Candidate checked = HaleyWakeTokenizer.prepare(assets, candidate.label());
        if (!checked.equals(candidate)) return false;
        FileOutputStream stream = file.startWrite();
        try {
            DataOutputStream output = new DataOutputStream(stream);
            output.writeInt(VERSION);
            output.writeUTF(checked.label());
            output.writeUTF(checked.pieces());
            output.flush();
            file.finishWrite(stream);
        } catch (IOException | RuntimeException failure) {
            file.failWrite(stream);
            throw failure;
        }
        if (!active().equals(checked)) throw new IOException("Could not verify the saved wake phrase.");
        return true;
    }

    private static HaleyWakeTokenizer.Candidate fallback() {
        return new HaleyWakeTokenizer.Candidate(DEFAULT, "");
    }
}