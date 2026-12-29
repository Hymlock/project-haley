package com.local.haley.agent;

import android.content.Context;
import android.content.SharedPreferences;
import android.os.SystemClock;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;

/**
 * A connected service writes down what the owner said (owner, Dec 12: the small recogniser on a
 * weak phone did not understand them). Used after her name, when Online features are on and the
 * service can listen; the phone's own recogniser hears the same words at the same time, and its
 * reading stands when the service cannot be reached, or when going online, the service or the
 * listener is changed before its answer is here. The sound is kept in memory only.
 */
public final class HaleyOnlineEars {
    private HaleyOnlineEars() {}
    private static final int RATE = 16000;
    /** After two failures in a row she stops waiting for it for a minute. */
    private static volatile int failed;
    private static volatile long restUntil;

    private static SharedPreferences flutter(Context c) {
        return c.getApplicationContext().getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE);
    }

    /** {provider, address, name} as the settings keep it (SettingsService.syncOnlineReady), or null. The key stays sealed. */
    private static String[] service(Context c) {
        SharedPreferences f = flutter(c);
        if (!f.getBoolean("flutter.haley_online_allowed", false) || f.getBoolean("flutter.local_first_privacy_mode", false)) return null;
        String kept = f.getString("flutter.haley_online_hearing", "");
        String[] at = kept == null ? new String[0] : kept.split("\\|", 3);
        return at.length == 3 && at[1].startsWith("https://") ? at : null;
    }

    static boolean ready(Context c) { return service(c) != null; }

    static String label(Context c) { String[] s = service(c); return s == null ? "" : s[2]; }

    /**
     * Everything that lets sound go to this service now, in one line; null when it may not. A
     * change of any part while a request is under way ends it, also off and on again (the turn).
     */
    private static String permit(Context c, String[] at) {
        if (at == null || !HaleyListener.ONLINE.equals(HaleyListener.choice(c))) return null;
        SharedPreferences f = flutter(c);
        long key = f.getLong("flutter.ai_key_turn_" + at[0], 0);
        if (key % 2 != 0) return null; // its key is being changed
        return String.join("|", at) + "|" + f.getLong("flutter.haley_online_turn", 0) + "|" + key;
    }

    /** The words in [sound], or null when the service did not answer in time or may no longer be used. */
    public static String hear(Context c, float[] sound, boolean log) {
        String[] at = service(c); // looked up once: what is permitted is exactly what is used
        String permit = permit(c, at);
        long began = SystemClock.elapsedRealtime();
        if (permit == null || began < restUntil) return null;
        String key = com.privateagent.private_agent.HaleySecrets.modelKey(c.getApplicationContext(), at[0]);
        if (key == null) return null;
        java.util.function.BooleanSupplier still = () -> permit.equals(permit(c, service(c)));
        try {
            String got = ask(at[0], at[1], key, sound, still);
            if (got == null) {
                HaleyDiagnostics.line("hearing online by=" + at[0] + " not used: going online, the service or the listener was changed");
                return null;
            }
            String said = new org.json.JSONObject(got).optString("text", "").trim();
            failed = 0;
            HaleyDiagnostics.line("hearing online by=" + at[0] + " [" + (log ? said : "not logged") + "] ms=" + (SystemClock.elapsedRealtime() - began)
                    + " soundMs=" + sound.length * 1000L / RATE);
            return said;
        } catch (IOException | org.json.JSONException | RuntimeException none) {
            if (!still.getAsBoolean()) return null; // changed meanwhile: not the service's failure
            if (++failed >= 2) { restUntil = SystemClock.elapsedRealtime() + 60_000; failed = 0; }
            HaleyDiagnostics.line("hearing online by=" + at[0] + " failed: " + none.getClass().getSimpleName()
                    + (none instanceof IOException && String.valueOf(none.getMessage()).startsWith("answered ") ? " " + none.getMessage() : "")
                    + " ms=" + (SystemClock.elapsedRealtime() - began));
            return null;
        } finally {
            java.util.Arrays.fill(sound, 0f);
        }
    }

    /** The service's answer. Null when [still] says no just before the sound goes out or once the answer is here. */
    static String ask(String provider, String address, String key, float[] sound, java.util.function.BooleanSupplier still) throws IOException {
        HttpURLConnection to = null;
        byte[] body = null;
        try {
            String edge = "haley" + Long.toHexString(System.nanoTime());
            body = form(provider, edge, sound);
            boolean openai = "openai".equals(provider);
            if (!still.getAsBoolean()) return null;
            to = (HttpURLConnection) new URL(address.replaceAll("/+$", "") + (openai ? "/audio/transcriptions" : "/stt")).openConnection();
            to.setInstanceFollowRedirects(false); // the key goes to this address only
            to.setConnectTimeout(2500);
            to.setReadTimeout(5000);
            to.setRequestMethod("POST");
            to.setDoOutput(true);
            to.setFixedLengthStreamingMode(body.length);
            to.setRequestProperty("Authorization", "Bearer " + key);
            to.setRequestProperty("Content-Type", "multipart/form-data; boundary=" + edge);
            OutputStream o = to.getOutputStream(); // connected now, which can take a while
            if (!still.getAsBoolean()) return null;
            o.write(body);
            o.close();
            int code = to.getResponseCode();
            if (code != 200) throw new IOException("answered " + code);
            ByteArrayOutputStream got = new ByteArrayOutputStream();
            try (InputStream in = to.getInputStream()) {
                byte[] part = new byte[4096];
                for (int n; (n = in.read(part)) > 0 && got.size() < 200_000; ) got.write(part, 0, n);
            }
            return still.getAsBoolean() ? got.toString("UTF-8") : null;
        } finally {
            if (body != null) java.util.Arrays.fill(body, (byte) 0);
            if (to != null) to.disconnect();
        }
    }

    /** The request: plain fields first, the sound last (xAI ignores what follows it). */
    static byte[] form(String provider, String edge, float[] sound) throws IOException {
        ByteArrayOutputStream b = new ByteArrayOutputStream(sound.length * 2 + 1024);
        if ("openai".equals(provider)) field(b, edge, "model", "gpt-transcribe");
        else field(b, edge, "keyterm", "Haley");
        b.write(("--" + edge + "\r\nContent-Disposition: form-data; name=\"file\"; filename=\"said.wav\"\r\nContent-Type: audio/wav\r\n\r\n")
                .getBytes(StandardCharsets.US_ASCII));
        int bytes = sound.length * 2;
        java.nio.ByteBuffer w = java.nio.ByteBuffer.allocate(44 + bytes).order(java.nio.ByteOrder.LITTLE_ENDIAN);
        w.put("RIFF".getBytes(StandardCharsets.US_ASCII)).putInt(36 + bytes).put("WAVEfmt ".getBytes(StandardCharsets.US_ASCII))
                .putInt(16).putShort((short) 1).putShort((short) 1).putInt(RATE).putInt(RATE * 2).putShort((short) 2).putShort((short) 16)
                .put("data".getBytes(StandardCharsets.US_ASCII)).putInt(bytes);
        for (float s : sound) w.putShort((short) Math.max(-32768, Math.min(32767, Math.round(s * 32767f))));
        b.write(w.array());
        b.write(("\r\n--" + edge + "--\r\n").getBytes(StandardCharsets.US_ASCII));
        return b.toByteArray();
    }

    private static void field(ByteArrayOutputStream b, String edge, String name, String value) throws IOException {
        b.write(("--" + edge + "\r\nContent-Disposition: form-data; name=\"" + name + "\"\r\n\r\n" + value + "\r\n").getBytes(StandardCharsets.UTF_8));
    }
}
