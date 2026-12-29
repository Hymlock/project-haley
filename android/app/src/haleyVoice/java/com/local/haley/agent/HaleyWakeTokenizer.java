package com.local.haley.agent;

import android.content.Context;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Locale;
import java.util.regex.Pattern;

/** Reuses the donor SentencePiece JNI without loading any translation engine. */
final class HaleyWakeTokenizer {
    private static final Pattern LABEL =
            Pattern.compile("[A-Za-z]+(?: [A-Za-z]+){0,4}");
    private static final int MAX_MODEL_BYTES = 300000;

    record Candidate(String label, String pieces) {}

    private HaleyWakeTokenizer() {}

    static Candidate prepare(Context assets, String entered) throws IOException {
        if (entered == null || entered.length() > 100) {
            throw new IOException("Choose a short wake phrase.");
        }
        String label = entered.trim().replaceAll(" +", " ");
        if (label.length() < 4 || label.length() > 40 || !LABEL.matcher(label).matches()) {
            throw new IOException("Choose one to five short English words.");
        }
        byte[] model;
        try (InputStream input = HaleyVoiceFiles.open(assets, HaleyVoiceFiles.wakeDir(assets), "voice/kws/", "bpe.model");
                ByteArrayOutputStream output = new ByteArrayOutputStream()) {
            byte[] buffer = new byte[4096];
            for (int n; (n = input.read(buffer)) != -1;) {
                if (n == 0) throw new IOException("Could not read the wake phrase model.");
                if (output.size() + n > MAX_MODEL_BYTES) {
                    throw new IOException("Wake phrase model is invalid.");
                }
                output.write(buffer, 0, n);
            }
            model = output.toByteArray();
        }
        byte[][] raw;
        try {
            raw = LocalTranslation.encodePieces(model,
                    label.toUpperCase(Locale.ROOT).getBytes(StandardCharsets.UTF_8));
        } catch (LinkageError error) {
            throw new IOException("Offline wake phrase tokenization is unavailable.", error);
        }
        if (raw == null || raw.length == 0 || raw.length > 32) {
            throw new IOException("The offline model could not prepare that phrase.");
        }
        ArrayList<String> pieces = new ArrayList<>(raw.length);
        for (byte[] token : raw) {
            if (token == null || token.length == 0 || token.length > 32) {
                throw new IOException("The offline model returned an invalid token.");
            }
            pieces.add(new String(token, StandardCharsets.UTF_8));
        }
        String line = String.join(" ", pieces);
        HaleyKeywordProbe.validatedKeywordLine(assets, line);
        return new Candidate(label, line);
    }
}
