package com.local.haley.agent.memory;

import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.RandomAccessFile;
import java.nio.ByteBuffer;
import java.nio.channels.FileChannel;
import java.nio.channels.FileLock;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.StandardCopyOption;
import java.security.GeneralSecurityException;
import java.security.MessageDigest;
import java.security.SecureRandom;
import java.util.Arrays;
import java.util.HashMap;
import java.util.Map;
import javax.crypto.Cipher;
import javax.crypto.SecretKey;
import javax.crypto.spec.GCMParameterSpec;

/**
 * Encrypted, versioned, single-writer store for one opaque UTF-8 payload
 * (the owner-memory JSON that Dart owns). Android-free so it can be host
 * tested; {@link AndroidKeystoreAead} supplies the key on a device.
 *
 * <p>File: {@code MAGIC(4) | version(8, big endian) | iv(12) | AES-GCM ciphertext+tag}.
 * The AAD is {@code MAGIC | version | storeId}, so a header edited to another
 * version, or a file from another store, fails authentication.
 *
 * <p>Writes: compare-and-set on the version, then tmp + fsync + atomic rename,
 * then a decrypting read-back that must return the exact payload and version.
 * Serialized by a per-path monitor (threads) plus an OS {@link FileLock} on a
 * sidecar (processes). The OS releases that lock when a process dies, so there
 * is no time-based eviction of a slow live writer.
 *
 * <p>Never written: plaintext of any kind, quarantine copies, or a fallback.
 * A file that cannot be decrypted is left exactly as it is (ciphertext) and
 * reported UNREADABLE until the owner resets.
 */
public final class SealedMemoryStore {
  public enum Status { OK, EMPTY, CONFLICT, TOO_LARGE, WRITE_FAILED, UNREADABLE, BAD_REQUEST, LOCKED }

  public static final class Snapshot {
    public final Status status;
    public final long version;
    public final String payload; // null unless OK
    public final String stamp; // opaque; only returned by checked loads

    Snapshot(Status status, long version, String payload) {
      this(status, version, payload, null);
    }

    Snapshot(Status status, long version, String payload, String stamp) {
      this.status = status;
      this.version = version;
      this.payload = payload;
      this.stamp = stamp;
    }

    public Map<String, Object> toMap() {
      Map<String, Object> m = new HashMap<>();
      m.put("status", status.name());
      m.put("version", version);
      m.put("payload", payload);
      if (stamp != null) m.put("stamp", stamp);
      return m;
    }
  }

  /** Authenticated encryption. Implementations must use a standard AEAD. */
  public interface Aead {
    byte[] seal(byte[] plain, byte[] aad) throws GeneralSecurityException;

    byte[] open(byte[] sealed, byte[] aad) throws GeneralSecurityException;
  }

  /** AES-256-GCM via JCA. The cipher picks the IV (required by Android Keystore). */
  public static final class JcaAesGcm implements Aead {
    private final SecretKey key;

    public JcaAesGcm(SecretKey key) {
      this.key = key;
    }

    @Override
    public byte[] seal(byte[] plain, byte[] aad) throws GeneralSecurityException {
      Cipher c = Cipher.getInstance("AES/GCM/NoPadding");
      c.init(Cipher.ENCRYPT_MODE, key);
      byte[] iv = c.getIV();
      if (iv == null || iv.length != IV_LEN) throw new GeneralSecurityException("unexpected IV");
      c.updateAAD(aad);
      byte[] ct = c.doFinal(plain);
      byte[] out = new byte[IV_LEN + ct.length];
      System.arraycopy(iv, 0, out, 0, IV_LEN);
      System.arraycopy(ct, 0, out, IV_LEN, ct.length);
      return out;
    }

    @Override
    public byte[] open(byte[] sealed, byte[] aad) throws GeneralSecurityException {
      if (sealed.length < IV_LEN + 16) throw new GeneralSecurityException("short");
      Cipher c = Cipher.getInstance("AES/GCM/NoPadding");
      c.init(Cipher.DECRYPT_MODE, key, new GCMParameterSpec(128, sealed, 0, IV_LEN));
      c.updateAAD(aad);
      return c.doFinal(sealed, IV_LEN, sealed.length - IV_LEN);
    }
  }

  /** Test-only fault points. */
  interface Faults {
    void at(String stage, File target) throws IOException;
  }

  static final int IV_LEN = 12;
  static final byte[] MAGIC = {'H', 'M', 'S', '1'};
  /** Largest payload accepted, in UTF-8 bytes. */
  public static final int MAX_PAYLOAD = 4 << 20;
  static final int MAX_FILE = 4 + 8 + IV_LEN + MAX_PAYLOAD + 16;

  private static final Map<String, Object> MONITORS = new HashMap<>();

  private final File file;
  private final File tmp;
  private final File lockFile;
  private final Aead aead;
  private final byte[] storeId;
  private final Object monitor;
  Faults faults = (s, f) -> {};
  /** Preview policy: while this says the device is locked, load, commit and reset quietly refuse (LOCKED) without touching the file. */
  public java.util.function.BooleanSupplier deviceLocked = () -> false;

  public SealedMemoryStore(File dir, String storeId, Aead aead) {
    this.file = new File(dir, storeId + ".sealed");
    this.tmp = new File(dir, storeId + ".sealed.tmp");
    this.lockFile = new File(dir, storeId + ".lock");
    this.aead = aead;
    this.storeId = storeId.getBytes(StandardCharsets.UTF_8);
    String key;
    try {
      key = file.getCanonicalPath();
    } catch (IOException e) {
      key = file.getAbsolutePath();
    }
    synchronized (MONITORS) {
      Object m = MONITORS.get(key);
      if (m == null) MONITORS.put(key, m = new Object());
      monitor = m;
    }
  }

  public Snapshot load() {
    return locked(ignored -> loadUnlocked(null));
  }

  /** Read the exact incarnation for an operation which waits for confirmation. */
  public Snapshot loadChecked() {
    return locked(this::loadUnlocked);
  }

  /** Writes {@code payload} as version {@code expected + 1} if the store is still at {@code expected}. */
  public Snapshot commit(long expected, String payload) {
    return commit(expected, payload, null);
  }

  public Snapshot commitChecked(long expected, String stamp, String payload) {
    if (stamp == null || !stamp.matches("[a-f0-9]{64}")) {
      return new Snapshot(Status.BAD_REQUEST, -1, null);
    }
    return commit(expected, payload, stamp);
  }

  private Snapshot commit(long expected, String payload, String stamp) {
    if (payload == null || expected < 0) return new Snapshot(Status.BAD_REQUEST, -1, null);
    byte[] plain = payload.getBytes(StandardCharsets.UTF_8);
    if (plain.length > MAX_PAYLOAD) return new Snapshot(Status.TOO_LARGE, -1, null);
    return locked(lock -> {
      Snapshot now = loadUnlocked(stamp == null ? null : lock);
      if (now.status != Status.OK && now.status != Status.EMPTY) return now;
      if (now.version != expected || (stamp != null && !stamp.equals(now.stamp))) {
        return new Snapshot(Status.CONFLICT, now.version, null);
      }
      long next = expected + 1;
      byte[] previous = null;
      try {
        previous = file.exists() ? readAll(file) : null;
        byte[] body = aead.seal(plain, aad(next));
        ByteBuffer out = ByteBuffer.allocate(4 + 8 + body.length);
        out.put(MAGIC).putLong(next).put(body);
        writeDurably(out.array());
        faults.at("after-rename", file);
      } catch (IOException | GeneralSecurityException | RuntimeException e) {
        restore(previous);
        return new Snapshot(Status.WRITE_FAILED, now.version, null);
      }
      Snapshot back = loadUnlocked(null);
      if (back.status != Status.OK || back.version != next || !payload.equals(back.payload)) {
        restore(previous);
        return new Snapshot(Status.WRITE_FAILED, now.version, null);
      }
      return back;
    });
  }

  /**
   * Owner chose to start over (also the only way out of UNREADABLE). A file that cannot be read is
   * set aside, still sealed, in case it can be recovered; one that can be read is really deleted.
   */
  public Snapshot reset() {
    return locked(lock -> {
      // Rotate before touching the sealed file. A crash can at worst reject an
      // old checked-empty preview; it cannot make that preview valid again.
      rotateEmptyStamp(lock);
      boolean damaged = file.exists() && loadUnlocked(null).status == Status.UNREADABLE;
      tmp.delete();
      File aside = new File(file.getPath() + ".damaged");
      if (aside.exists() && !aside.delete()) return new Snapshot(Status.WRITE_FAILED, -1, null);
      if (damaged) return file.renameTo(aside) ? new Snapshot(Status.EMPTY, 0, null) : new Snapshot(Status.WRITE_FAILED, -1, null);
      if (file.exists() && !file.delete()) return new Snapshot(Status.WRITE_FAILED, -1, null);
      return new Snapshot(Status.EMPTY, 0, null);
    });
  }

  private Snapshot loadUnlocked(RandomAccessFile stampFile) {
    tmp.delete(); // an orphan from a crash mid-write is ciphertext, and never authoritative
    try {
      if (!file.exists()) return new Snapshot(Status.EMPTY, 0, null,
          stampFile == null ? null : emptyStamp(stampFile));
      if (file.length() > MAX_FILE || file.length() < 4 + 8 + IV_LEN + 16) {
        return new Snapshot(Status.UNREADABLE, -1, null);
      }
      byte[] bytes = readAll(file);
      ByteBuffer in = ByteBuffer.wrap(bytes);
      byte[] magic = new byte[4];
      in.get(magic);
      if (!Arrays.equals(magic, MAGIC)) return new Snapshot(Status.UNREADABLE, -1, null);
      long version = in.getLong();
      byte[] body = new byte[in.remaining()];
      in.get(body);
      byte[] plain = aead.open(body, aad(version));
      String stamp = stampFile == null ? null : hex(MessageDigest.getInstance("SHA-256").digest(bytes));
      return new Snapshot(Status.OK, version, new String(plain, StandardCharsets.UTF_8), stamp);
    } catch (IOException | GeneralSecurityException | RuntimeException e) {
      return new Snapshot(Status.UNREADABLE, -1, null);
    }
  }

  private static final SecureRandom RANDOM = new SecureRandom();
  private static final int STAMP_BYTES = 32;

  private static String emptyStamp(RandomAccessFile lock) throws IOException {
    if (lock.length() != STAMP_BYTES) rotateEmptyStamp(lock);
    lock.seek(0);
    byte[] value = new byte[STAMP_BYTES];
    lock.readFully(value);
    return hex(value);
  }

  private static void rotateEmptyStamp(RandomAccessFile lock) throws IOException {
    byte[] value = new byte[STAMP_BYTES];
    RANDOM.nextBytes(value);
    lock.seek(0);
    lock.write(value);
    lock.setLength(value.length);
    lock.getFD().sync();
  }

  private static String hex(byte[] bytes) {
    final char[] digits = "0123456789abcdef".toCharArray();
    final char[] out = new char[bytes.length * 2];
    for (int i = 0; i < bytes.length; i++) {
      int b = bytes[i] & 255;
      out[i * 2] = digits[b >>> 4];
      out[i * 2 + 1] = digits[b & 15];
    }
    return new String(out);
  }

  private byte[] aad(long version) {
    return ByteBuffer.allocate(4 + 8 + storeId.length).put(MAGIC).putLong(version).put(storeId).array();
  }

  private void writeDurably(byte[] bytes) throws IOException {
    try (FileOutputStream o = new FileOutputStream(tmp)) {
      o.write(bytes);
      o.flush();
      o.getFD().sync();
    }
    faults.at("before-rename", tmp);
    Files.move(tmp.toPath(), file.toPath(), StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE);
  }

  private void restore(byte[] previous) {
    try {
      tmp.delete();
      if (previous == null) {
        file.delete();
      } else {
        writeDurably(previous);
      }
    } catch (IOException | RuntimeException ignored) {
      // Next load authenticates whatever is there; a damaged file reads as UNREADABLE, never as plaintext.
    }
  }

  private interface Body {
    Snapshot run(RandomAccessFile lock) throws IOException;
  }

  @SuppressWarnings("try") // the FileLock is held for the body's duration, never referenced
  private Snapshot locked(Body body) {
    if (deviceLocked.getAsBoolean()) return new Snapshot(Status.LOCKED, -1, null);
    synchronized (monitor) {
      File dir = file.getParentFile();
      if (dir != null && !dir.isDirectory() && !dir.mkdirs()) return new Snapshot(Status.WRITE_FAILED, -1, null);
      try (RandomAccessFile raf = new RandomAccessFile(lockFile, "rw");
          FileChannel ch = raf.getChannel();
          FileLock ignored = ch.lock()) {
        if (deviceLocked.getAsBoolean()) return new Snapshot(Status.LOCKED, -1, null);
        return body.run(raf);
      } catch (IOException e) {
        return new Snapshot(Status.WRITE_FAILED, -1, null);
      }
    }
  }

  static byte[] readAll(File f) throws IOException {
    try (InputStream in = new FileInputStream(f)) {
      ByteArrayOutputStream out = new ByteArrayOutputStream();
      byte[] buf = new byte[8192];
      int n;
      while ((n = in.read(buf)) > 0) {
        out.write(buf, 0, n);
        if (out.size() > MAX_FILE) throw new IOException("too large");
      }
      return out.toByteArray();
    }
  }
}
