package com.local.haley.agent.move;

import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.DataInputStream;
import java.io.DataOutputStream;
import java.io.EOFException;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.security.SecureRandom;
import javax.crypto.Cipher;
import javax.crypto.SecretKeyFactory;
import javax.crypto.spec.GCMParameterSpec;
import javax.crypto.spec.PBEKeySpec;
import javax.crypto.spec.SecretKeySpec;

/**
 * The one file that carries Haley from one copy to another: named entries, sealed with the owner's
 * six words. Plain Java, tested on the PC (tool/MoveArchiveTest.java).
 *
 * <p>{@code MAGIC(8) | rounds(4) | salt(16) | noncePrefix(7)}, then chunks of AES-256-GCM over at
 * most 1 MiB. Each chunk's nonce is the prefix, its number and whether it is the last, and the
 * header is authenticated with every chunk, so a chunk that is changed, moved, left out or cut off
 * fails. Nothing is ever written in the clear.
 */
public final class MoveArchive {
  private MoveArchive() {}

  static final byte[] MAGIC = "HALEYMV1".getBytes(StandardCharsets.US_ASCII);
  static final int ROUNDS = 600_000, CHUNK = 1 << 20, TAG = 16, HEADER = 8 + 4 + 16 + 7;

  /** The words do not open it, or the file is not one of ours, or it is damaged. */
  public static final class Refused extends IOException {
    public enum Why { NOT_OURS, WRONG_WORDS, DAMAGED }
    public final Why why;
    Refused(Why why) { super(why.name()); this.why = why; }
  }

  private static SecretKeySpec key(String words, byte[] salt, int rounds) throws GeneralSecurityException {
    PBEKeySpec spec = new PBEKeySpec(plain(words).toCharArray(), salt, rounds, 256);
    try {
      return new SecretKeySpec(SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256").generateSecret(spec).getEncoded(), "AES");
    } finally {
      spec.clearPassword();
    }
  }

  /** Capitals, commas and extra spaces do not matter when the words are typed back. */
  static String plain(String words) {
    return words.toLowerCase(java.util.Locale.ROOT).replaceAll("[^a-z]+", " ").trim();
  }

  private static byte[] nonce(byte[] prefix, int number, boolean last) {
    return ByteBuffer.allocate(12).put(prefix).putInt(number).put((byte) (last ? 1 : 0)).array();
  }

  /** Writes entries. {@link #close} without {@link #finish} leaves a file that does not open. */
  public static final class Writer implements AutoCloseable {
    private final OutputStream out;
    private final Cipher cipher;
    private final SecretKeySpec key;
    private final byte[] header, prefix = new byte[7], buffer = new byte[CHUNK];
    private int held, number;
    private long entries;
    private boolean finished;
    public long written;

    public Writer(OutputStream out, String words) throws IOException {
      this(out, words, ROUNDS);
    }

    Writer(OutputStream out, String words, int rounds) throws IOException {
      this.out = out;
      byte[] salt = new byte[16];
      SecureRandom random = new SecureRandom();
      random.nextBytes(salt);
      random.nextBytes(prefix);
      header = ByteBuffer.allocate(HEADER).put(MAGIC).putInt(rounds).put(salt).put(prefix).array();
      try {
        key = key(words, salt, rounds);
        cipher = Cipher.getInstance("AES/GCM/NoPadding");
      } catch (GeneralSecurityException e) {
        throw new IOException("no cipher", e);
      }
      out.write(header);
    }

    /** One entry of exactly {@code size} bytes; fewer or more fails the whole archive. */
    public void entry(String name, long size, InputStream from) throws IOException {
      byte[] n = name.getBytes(StandardCharsets.UTF_8);
      put(ByteBuffer.allocate(1 + 2 + n.length + 8).put((byte) 1).putShort((short) n.length).put(n).putLong(size).array(), 1 + 2 + n.length + 8);
      byte[] b = new byte[64 << 10];
      long left = size;
      while (left > 0) {
        int got = from.read(b, 0, (int) Math.min(b.length, left));
        if (got < 0) throw new EOFException(name + " became shorter while it was read");
        put(b, got);
        left -= got;
      }
      entries++;
    }

    public void entry(String name, byte[] bytes) throws IOException {
      entry(name, bytes.length, new ByteArrayInputStream(bytes));
    }

    private void put(byte[] b, int n) throws IOException {
      int at = 0;
      while (at < n) {
        if (held == CHUNK) flush(false);
        int take = Math.min(n - at, CHUNK - held);
        System.arraycopy(b, at, buffer, held, take);
        held += take;
        at += take;
      }
      written += n;
    }

    private void flush(boolean last) throws IOException {
      try {
        cipher.init(Cipher.ENCRYPT_MODE, key, new GCMParameterSpec(128, nonce(prefix, number++, last)));
        cipher.updateAAD(header);
        out.write(cipher.doFinal(buffer, 0, held));
      } catch (GeneralSecurityException e) {
        throw new IOException("sealing failed", e);
      }
      held = 0;
    }

    public void finish() throws IOException {
      put(ByteBuffer.allocate(9).put((byte) 0).putLong(entries).array(), 9);
      flush(true);
      out.flush();
      finished = true;
    }

    @Override public void close() throws IOException {
      java.util.Arrays.fill(buffer, (byte) 0);
      if (finished) out.close();
      else try { out.close(); } catch (IOException abandoned) { /* it is no archive anyway */ }
    }
  }

  /** What is done with each entry. All of {@code data} need not be read. */
  public interface Each {
    void entry(String name, long size, InputStream data) throws IOException;
  }

  /**
   * Reads every entry and then checks the end. Entries reach {@code each} before the whole file is
   * known to be good, so they may only be staged until this returns.
   */
  public static long read(InputStream in, String words, Each each) throws IOException {
    Opened plain = new Opened(in, words);
    DataInputStream d = new DataInputStream(plain);
    long entries = 0;
    while (true) {
      int kind = d.read();
      if (kind == 0) {
        if (d.readLong() != entries || d.read() != -1) throw new Refused(Refused.Why.DAMAGED);
        return entries;
      }
      if (kind != 1) throw new Refused(Refused.Why.DAMAGED);
      byte[] name = new byte[d.readUnsignedShort()];
      d.readFully(name);
      long size = d.readLong();
      if (size < 0) throw new Refused(Refused.Why.DAMAGED);
      Part part = new Part(d, size);
      each.entry(new String(name, StandardCharsets.UTF_8), size, part);
      part.skipRest();
      entries++;
    }
  }

  private static final class Part extends InputStream {
    private final InputStream in;
    private long left;
    Part(InputStream in, long size) { this.in = in; left = size; }
    @Override public int read() throws IOException {
      byte[] one = new byte[1];
      return read(one, 0, 1) < 0 ? -1 : one[0] & 0xff;
    }
    @Override public int read(byte[] b, int off, int len) throws IOException {
      if (len == 0) return 0;
      if (left == 0) return -1;
      int got = in.read(b, off, (int) Math.min(len, left));
      if (got < 0) throw new Refused(Refused.Why.DAMAGED);
      left -= got;
      return got;
    }
    void skipRest() throws IOException {
      byte[] b = new byte[64 << 10];
      while (read(b, 0, b.length) > 0) { /* past it */ }
    }
  }

  private static final class Opened extends InputStream {
    private final InputStream in;
    private final byte[] header = new byte[HEADER], prefix = new byte[7];
    private final SecretKeySpec key;
    private final Cipher cipher;
    private byte[] next, plain = new byte[0];
    private int nextSize, at, number;
    private boolean ended;

    Opened(InputStream in, String words) throws IOException {
      this.in = in;
      if (fill(header, HEADER) != HEADER) throw new Refused(Refused.Why.NOT_OURS);
      ByteBuffer h = ByteBuffer.wrap(header);
      byte[] magic = new byte[8], salt = new byte[16];
      h.get(magic);
      int rounds = h.getInt();
      h.get(salt).get(prefix);
      if (!java.util.Arrays.equals(magic, MAGIC) || rounds < 1_000 || rounds > 5_000_000) throw new Refused(Refused.Why.NOT_OURS);
      try {
        key = key(words, salt, rounds);
        cipher = Cipher.getInstance("AES/GCM/NoPadding");
      } catch (GeneralSecurityException e) {
        throw new IOException("no cipher", e);
      }
      next = new byte[CHUNK + TAG];
      nextSize = fill(next, next.length);
    }

    private int fill(byte[] b, int want) throws IOException {
      int n = 0;
      while (n < want) {
        int got = in.read(b, n, want - n);
        if (got < 0) break;
        n += got;
      }
      return n;
    }

    private boolean more() throws IOException {
      if (ended) return false;
      byte[] now = next;
      int size = nextSize;
      next = new byte[CHUNK + TAG];
      nextSize = size == CHUNK + TAG ? fill(next, next.length) : 0;
      boolean last = nextSize == 0;
      try {
        if (size < TAG) throw new GeneralSecurityException("short");
        cipher.init(Cipher.DECRYPT_MODE, key, new GCMParameterSpec(128, nonce(prefix, number, last)));
        cipher.updateAAD(header);
        plain = cipher.doFinal(now, 0, size);
      } catch (GeneralSecurityException e) {
        // The first chunk opens with the right words unless it is damaged itself; the words are
        // by far the likelier reason, unless the file was cut off inside it.
        throw new Refused(number == 0 ? Refused.Why.WRONG_WORDS : Refused.Why.DAMAGED);
      }
      number++;
      at = 0;
      ended = last;
      return plain.length > 0 || more();
    }

    @Override public int read() throws IOException {
      if (at == plain.length && !more()) return -1;
      return plain[at++] & 0xff;
    }

    @Override public int read(byte[] b, int off, int len) throws IOException {
      if (len == 0) return 0;
      if (at == plain.length && !more()) return -1;
      int n = Math.min(len, plain.length - at);
      System.arraycopy(plain, at, b, off, n);
      at += n;
      return n;
    }
  }

  // ---- preferences as bytes: each value with its own type, so nothing turns into text on the way ----

  /** Boolean, Integer, Long, Float, String and sets of strings, which is all Android keeps. */
  public static byte[] prefs(java.util.Map<String, ?> all) throws IOException {
    ByteArrayOutputStream bytes = new ByteArrayOutputStream();
    DataOutputStream o = new DataOutputStream(bytes);
    o.writeInt(all.size());
    for (java.util.Map.Entry<String, ?> e : all.entrySet()) {
      text(o, e.getKey());
      Object v = e.getValue();
      if (v instanceof Boolean b) { o.writeByte('b'); o.writeBoolean(b); }
      else if (v instanceof Integer i) { o.writeByte('i'); o.writeInt(i); }
      else if (v instanceof Long l) { o.writeByte('l'); o.writeLong(l); }
      else if (v instanceof Float f) { o.writeByte('f'); o.writeFloat(f); }
      else if (v instanceof String s) { o.writeByte('s'); text(o, s); }
      else if (v instanceof java.util.Set<?> s) {
        o.writeByte('S');
        o.writeInt(s.size());
        for (Object one : s) text(o, String.valueOf(one));
      } else throw new IOException("unknown kind of setting");
    }
    return bytes.toByteArray();
  }

  public static java.util.Map<String, Object> prefs(byte[] bytes) throws IOException {
    DataInputStream d = new DataInputStream(new ByteArrayInputStream(bytes));
    java.util.Map<String, Object> out = new java.util.LinkedHashMap<>();
    for (int n = d.readInt(); n > 0; n--) {
      String key = text(d);
      int kind = d.readByte();
      out.put(key, switch (kind) {
        case 'b' -> d.readBoolean();
        case 'i' -> d.readInt();
        case 'l' -> d.readLong();
        case 'f' -> d.readFloat();
        case 's' -> text(d);
        case 'S' -> {
          java.util.Set<String> s = new java.util.LinkedHashSet<>();
          for (int k = d.readInt(); k > 0; k--) s.add(text(d));
          yield s;
        }
        default -> throw new Refused(Refused.Why.DAMAGED);
      });
    }
    return out;
  }

  private static void text(DataOutputStream o, String s) throws IOException {
    byte[] b = s.getBytes(StandardCharsets.UTF_8);
    o.writeInt(b.length);
    o.write(b);
  }

  private static String text(DataInputStream d) throws IOException {
    int n = d.readInt();
    if (n < 0 || n > d.available()) throw new Refused(Refused.Why.DAMAGED);
    byte[] b = new byte[n];
    d.readFully(b);
    return new String(b, StandardCharsets.UTF_8);
  }
}
