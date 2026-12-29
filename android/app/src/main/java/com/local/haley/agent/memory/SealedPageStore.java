package com.local.haley.agent.memory;

import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.StandardCopyOption;
import java.security.GeneralSecurityException;
import java.io.RandomAccessFile;
import java.nio.channels.FileChannel;
import java.nio.channels.FileLock;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.Map;
import java.util.UUID;
import java.util.List;
import java.util.regex.Pattern;

/**
 * Memory v2 S1.3b: sealed pages for the add-only log.
 *
 * Each page is its own AES-GCM file. The AAD is {@code MAGIC | schema | storeId | name},
 * so a page copied, renamed or swapped onto another name fails to open, rather than
 * being read as the wrong page. Writes go to a temp file, fsync, then an atomic rename;
 * no plaintext ever touches disk. Atomicity across pages is the manifest's job
 * (MemoryLog in haley_core); this class only promises one name at a time.
 */
public final class SealedPageStore {
  static final byte[] MAGIC = {'H', 'M', 'P', '1'};
  static final int SCHEMA = 1;
  public static final int MAX_PAGE = 1 << 20;
  private static final Pattern NAME = Pattern.compile("^(manifest|p[0-9a-f]{12})$");

  private final File dir;
  private final byte[] storeId;
  private final SealedMemoryStore.Aead aead;
  /** While this says the device is locked, every call refuses without touching disk. */
  public java.util.function.BooleanSupplier deviceLocked = () -> false;

  /** One writer lease per log folder, shared by every instance in this process. */
  private static final class Lease {
    String token;
    FileChannel channel;
    FileLock lock;
  }
  private static final Map<String, Lease> LEASES = new HashMap<>();
  private final Lease lease;

  public SealedPageStore(File dir, String storeId, SealedMemoryStore.Aead aead) {
    this.dir = dir;
    this.storeId = storeId.getBytes(StandardCharsets.UTF_8);
    this.aead = aead;
    String key;
    try {
      key = dir.getCanonicalPath();
    } catch (IOException e) {
      key = dir.getAbsolutePath();
    }
    synchronized (LEASES) {
      Lease l = LEASES.get(key);
      if (l == null) LEASES.put(key, l = new Lease());
      lease = l;
    }
  }

  /**
   * Takes the folder's writer lease (in-process monitor plus a FileLock for other
   * processes), waiting up to {@code waitMs}. Returns a token every write, delete and
   * list must present, or null when another writer still holds it.
   */
  public String acquire(long waitMs) throws IOException {
    if (deviceLocked.getAsBoolean()) throw new Locked();
    long until = System.currentTimeMillis() + waitMs;
    synchronized (lease) {
      while (lease.token != null) {
        long left = until - System.currentTimeMillis();
        if (left <= 0) return null;
        try {
          lease.wait(left);
        } catch (InterruptedException e) {
          Thread.currentThread().interrupt();
          return null;
        }
      }
      if (!dir.isDirectory() && !dir.mkdirs()) throw new IOException("no log folder");
      FileChannel ch = new RandomAccessFile(new File(dir, "log.lock"), "rw").getChannel();
      FileLock fl = null;
      while (fl == null) {
        fl = ch.tryLock();
        if (fl == null) {
          if (System.currentTimeMillis() >= until) {
            ch.close();
            return null;
          }
          try {
            lease.wait(20);
          } catch (InterruptedException e) {
            ch.close();
            Thread.currentThread().interrupt();
            return null;
          }
        }
      }
      lease.channel = ch;
      lease.lock = fl;
      lease.token = UUID.randomUUID().toString();
      return lease.token;
    }
  }

  public void release(String token) throws IOException {
    synchronized (lease) {
      if (token == null || !token.equals(lease.token)) return;
      try {
        if (lease.lock != null) lease.lock.release();
        if (lease.channel != null) lease.channel.close();
      } finally {
        lease.token = null;
        lease.lock = null;
        lease.channel = null;
        lease.notifyAll();
      }
    }
  }

  private void holding(String token) throws IOException {
    synchronized (lease) {
      if (token == null || !token.equals(lease.token)) throw new IOException("not the log writer");
    }
  }

  public static final class Locked extends IOException {
    Locked() { super("locked"); }
  }

  private static String checked(String name) throws IOException {
    if (name == null || !NAME.matcher(name).matches()) throw new IOException("bad page name");
    return name;
  }

  private byte[] aad(String name) {
    byte[] n = name.getBytes(StandardCharsets.UTF_8);
    return ByteBuffer.allocate(4 + 4 + storeId.length + 1 + n.length)
        .put(MAGIC).putInt(SCHEMA).put(storeId).put((byte) 0).put(n).array();
  }

  private File file(String name) {
    return new File(dir, name + ".page");
  }

  /** Null when the page does not exist. Throws when it exists but does not authenticate. */
  public synchronized byte[] read(String name) throws IOException {
    if (deviceLocked.getAsBoolean()) throw new Locked();
    File f = file(checked(name));
    if (!f.exists()) return null;
    byte[] sealed = SealedMemoryStore.readAll(f);
    if (sealed.length < 4 + SealedMemoryStore.IV_LEN + 16 || sealed.length > MAX_PAGE + 64) throw new IOException("bad page size");
    for (int i = 0; i < 4; i++) if (sealed[i] != MAGIC[i]) throw new IOException("not a page");
    try {
      byte[] body = new byte[sealed.length - 4];
      System.arraycopy(sealed, 4, body, 0, body.length);
      return aead.open(body, aad(name));
    } catch (GeneralSecurityException e) {
      throw new IOException("page does not authenticate", e);
    }
  }

  public synchronized void write(String token, String name, byte[] plain) throws IOException {
    if (deviceLocked.getAsBoolean()) throw new Locked();
    holding(token);
    checked(name);
    if (plain.length > MAX_PAGE) throw new IOException("page too large");
    if (!dir.isDirectory() && !dir.mkdirs()) throw new IOException("no log folder");
    byte[] body;
    try {
      body = aead.seal(plain, aad(name));
    } catch (GeneralSecurityException e) {
      throw new IOException("seal failed", e);
    }
    File tmp = new File(dir, name + ".page.tmp");
    try (FileOutputStream o = new FileOutputStream(tmp)) {
      o.write(MAGIC);
      o.write(body);
      o.flush();
      o.getFD().sync();
    }
    Files.move(tmp.toPath(), file(name).toPath(), StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE);
  }

  public synchronized void delete(String token, String name) throws IOException {
    if (deviceLocked.getAsBoolean()) throw new Locked();
    holding(token);
    File f = file(checked(name));
    if (f.exists() && !f.delete()) throw new IOException("delete failed");
  }

  /** Page names present, plus leftover temp files removed (writer only). */
  public synchronized List<String> list(String token) throws IOException {
    if (deviceLocked.getAsBoolean()) throw new Locked();
    holding(token);
    List<String> out = new ArrayList<>();
    File[] files = dir.listFiles();
    if (files == null) return out;
    for (File f : files) {
      String n = f.getName();
      if (n.equals("log.lock")) {
        continue;
      } else if (n.endsWith(".page.tmp")) {
        f.delete();
      } else if (n.endsWith(".page")) {
        String name = n.substring(0, n.length() - 5);
        if (NAME.matcher(name).matches()) out.add(name);
      }
    }
    return out;
  }
}
