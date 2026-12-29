package com.local.haley.agent;

import java.io.File;
import java.io.IOException;
import java.nio.ByteBuffer;
import java.nio.file.Files;
import java.security.GeneralSecurityException;
import java.security.SecureRandom;
import java.util.ArrayList;
import java.util.List;

import javax.crypto.Cipher;
import javax.crypto.SecretKey;
import javax.crypto.spec.GCMParameterSpec;

/**
 * The recorded wake clips of one word (owner, Dec 13: "Training ... should absolutely use
 * recorded voice to build the memory"): the 2.5 s the detector heard up to each wake that got
 * a label, packed without loss and sealed with a key that never leaves the phone. They live in
 * the word's own learning folder, so they are never backed up and are erased with that
 * learning (Off, Reset, and for a custom word a change of word). They leave only as WAV copies in
 * the owner's own confirmed export of personal data. A rolling pool: the newest CAP real wakes and the newest CAP false wakes, the oldest
 * replaced. A false wake's clip can hold other people's voices or the television.
 *
 * What the clips are for: the numbers learning works on are worked out from the sound by the
 * detector built into the app. When an update brings a new detector, those numbers no longer
 * fit it; the clips are run through the new one (HaleyWakeWiring.relearn), so what she learned
 * about the owner's voice is carried over instead of starting again. Plain Java; callers hold
 * the store's lock (HaleyWakeStore.withData).
 */
final class HaleyWakeClips {
    static final String DIR = "clips";
    /** Clips kept of each kind (measured: about 40 KB each, so about 16 MB for a full pool of both). */
    static final int CAP = 200;
    /** What is kept of each wake: the ring up to the wake frame, exactly what its features were worked out from. */
    static final int CLIP_MS = HaleyWakeChecker.RING_MS;

    private HaleyWakeClips() { }

    /** Seals and opens a clip. On the phone the key is in the Android Keystore (HaleyWakeClipKey). */
    interface Seal {
        byte[] seal(byte[] plain) throws GeneralSecurityException;
        byte[] open(byte[] sealed) throws GeneralSecurityException;
    }

    /** AES-256-GCM with a fresh nonce for every clip. */
    static Seal aes(SecretKey key) {
        return new Seal() {
            @Override public byte[] seal(byte[] plain) throws GeneralSecurityException {
                Cipher c = Cipher.getInstance("AES/GCM/NoPadding");
                c.init(Cipher.ENCRYPT_MODE, key);
                byte[] iv = c.getIV(), body = c.doFinal(plain);
                return ByteBuffer.allocate(1 + iv.length + body.length).put((byte) iv.length).put(iv).put(body).array();
            }
            @Override public byte[] open(byte[] sealed) throws GeneralSecurityException {
                if (sealed == null || sealed.length < 2 || sealed[0] < 12 || sealed.length < 1 + sealed[0] + 16) throw new GeneralSecurityException("not a sealed clip");
                Cipher c = Cipher.getInstance("AES/GCM/NoPadding");
                c.init(Cipher.DECRYPT_MODE, key, new GCMParameterSpec(128, sealed, 1, sealed[0]));
                return c.doFinal(sealed, 1 + sealed[0], sealed.length - 1 - sealed[0]);
            }
        };
    }

    /** A key for tests and for nothing else. */
    static SecretKey testKey() {
        byte[] k = new byte[32];
        new SecureRandom().nextBytes(k);
        return new javax.crypto.spec.SecretKeySpec(k, "AES");
    }

    /** The clip of a wake, packed and sealed; null when it cannot be (then only its numbers are kept). */
    static byte[] make(Seal seal, float[] ring, int length) {
        if (seal == null || ring == null || length <= 0 || length > ring.length) return null;
        try {
            int keep = Math.min(length, CLIP_MS * HaleyWakeClipCodec.RATE / 1000);
            float[] last = keep == length ? ring : java.util.Arrays.copyOfRange(ring, length - keep, length);
            byte[] packed = HaleyWakeClipCodec.pack(last, keep);
            return packed.length == 0 ? null : seal.seal(packed);
        } catch (GeneralSecurityException | RuntimeException failed) {
            return null;
        }
    }

    /** The sound of a kept clip, or null when it cannot be opened (another key, damage). */
    static float[] sound(Seal seal, File clip) {
        try {
            return seal == null ? null : HaleyWakeClipCodec.unpack(seal.open(Files.readAllBytes(clip.toPath())));
        } catch (GeneralSecurityException | IOException | RuntimeException failed) {
            return null;
        }
    }

    /** An ordinary 16-bit mono WAV of it. */
    static byte[] wav(float[] sound) {
        if (sound == null) return null;
        int bytes = sound.length * 2, rate = HaleyWakeClipCodec.RATE;
        ByteBuffer out = ByteBuffer.allocate(44 + bytes).order(java.nio.ByteOrder.LITTLE_ENDIAN);
        out.put(new byte[] {'R', 'I', 'F', 'F'}).putInt(36 + bytes).put(new byte[] {'W', 'A', 'V', 'E', 'f', 'm', 't', ' '})
                .putInt(16).putShort((short) 1).putShort((short) 1).putInt(rate).putInt(rate * 2).putShort((short) 2).putShort((short) 16)
                .put(new byte[] {'d', 'a', 't', 'a'}).putInt(bytes);
        for (float v : sound) out.putShort((short) Math.round(v * 32768f));
        return out.array();
    }

    static final class Entry {
        final boolean real;
        final long attempt;
        final File file;
        Entry(boolean real, long attempt, File file) { this.real = real; this.attempt = attempt; this.file = file; }
    }

    /** Every kept clip, oldest first. */
    static List<Entry> list(File data) {
        List<Entry> out = new ArrayList<>();
        File[] files = new File(data, DIR).listFiles();
        if (files == null) return out;
        for (File f : files) {
            String n = f.getName();
            if (!n.endsWith(".clip") || n.length() < 8 || (n.charAt(0) != 'r' && n.charAt(0) != 'f') || n.charAt(1) != '-') continue;
            try { out.add(new Entry(n.charAt(0) == 'r', Long.parseLong(n.substring(2, n.length() - 5)), f)); }
            catch (NumberFormatException other) { /* not ours */ }
        }
        out.sort((a, b) -> Long.compare(a.attempt, b.attempt));
        return out;
    }

    /** Keeps the sealed clip of wake [attempt]; the oldest of its kind beyond CAP are deleted. */
    static void add(File data, HaleyWakeBudget budget, boolean real, long attempt, byte[] sealed) throws IOException {
        if (sealed == null || sealed.length == 0) return;
        File dir = new File(data, DIR);
        if (!dir.isDirectory() && !dir.mkdirs()) throw new IOException("no clip folder");
        if (!budget.fits(HaleyWakeBudget.used(data.getParentFile()), sealed.length)) return;
        HaleyWakeStarter.writeDurably(new File(dir, (real ? "r-" : "f-") + attempt + ".clip"), sealed);
        int kept = 0;
        List<Entry> all = list(data);
        for (int i = all.size() - 1; i >= 0; i--) {
            Entry e = all.get(i);
            if (e.real == real && ++kept > CAP && !e.file.delete()) throw new IOException("old clip kept");
        }
    }

    static int count(File data, boolean real) {
        int n = 0;
        for (Entry e : list(data)) if (e.real == real) n++;
        return n;
    }

    /** Bytes the kept clips take. */
    static long bytes(File data) {
        long sum = 0;
        for (Entry e : list(data)) sum += e.file.length();
        return sum;
    }

    /** The clear button: every clip of this word is deleted; what was learned from them stays. */
    static void clear(File data) throws IOException {
        for (Entry e : list(data)) if (!e.file.delete()) throw new IOException("clip kept");
        File dir = new File(data, DIR);
        if (dir.isDirectory()) dir.delete();
    }
}
