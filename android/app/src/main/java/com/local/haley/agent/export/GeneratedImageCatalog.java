package com.local.haley.agent.export;

import java.io.File;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.AtomicMoveNotSupportedException;
import java.nio.file.Files;
import java.nio.file.StandardCopyOption;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.UUID;
import java.util.regex.Pattern;

/**
 * App-private catalog of images Haley generated, the source side of
 * {@link SafExportWriter}. Root is e.g. new File(context.getNoBackupFilesDir(),
 * "haley/generated"); the image engine calls {@link #register} once a PNG is
 * fully written. Content version = SHA-256 recorded at registration; if the
 * bytes on disk change, {@link #current} reports the new hash as the
 * version, so a pending export sees STALE_SOURCE instead of copying them.
 */
public final class GeneratedImageCatalog implements SafExportWriter.Artifacts {
  private static final Pattern ID = Pattern.compile("^g[0-9]{13}-[0-9a-f]{8}$");
  private static final int MAX_BYTES = 64 * 1024 * 1024;
  private final File root;

  public GeneratedImageCatalog(File root) {
    this.root = root;
  }

  public static final class Entry {
    public final String id;
    public final String contentVersion;
    public final String label;
    public final long createdAtMs;
    public final String audioKind;

    Entry(String id, String contentVersion, String label, long createdAtMs, String audioKind) {
      this.id = id;
      this.contentVersion = contentVersion;
      this.label = label;
      this.createdAtMs = createdAtMs;
      this.audioKind = audioKind;
    }
  }

  /** Told of every new item, whoever made it: it is then filed in the owner's folder. */
  public static volatile Runnable onMade = () -> {};

  /** How long a WAV lasts, from its header; 0 for anything else. */
  public synchronized double seconds(String id) {
    if (id == null || !ID.matcher(id).matches()) return 0;
    File f = new File(root, id + ".wav");
    try (java.io.RandomAccessFile in = new java.io.RandomAccessFile(f, "r")) {
      in.seek(28);
      int rate = Integer.reverseBytes(in.readInt());
      return rate <= 0 ? 0 : (f.length() - 44) / (double) rate;
    } catch (IOException none) {
      return 0;
    }
  }

  /** Store a finished WAV (audio generation). Returns its new id. */
  public synchronized String registerWav(byte[] wav, String label, long nowMs) throws IOException {
    return registerWav(wav, label, nowMs, "");
  }

  public synchronized String registerWav(byte[] wav, String label, long nowMs, String audioKind) throws IOException {
    if (!WavFormat.isWav(wav)) {
      throw new IOException("Not a WAV.");
    }
    if (!root.isDirectory() && !root.mkdirs()) throw new IOException("No catalog dir.");
    String id = String.format("g%013d-%s", nowMs, UUID.randomUUID().toString().substring(0, 8));
    String sha = SafExportWriter.sha256(wav);
    String clean = SafExportWriter.cleanLabel(label);
    atomicWrite(new File(root, id + ".wav"), wav);
    atomicWrite(new File(root, id + ".meta"),
        (sha + "\n" + nowMs + "\n" + clean + "\n" + knownAudioKind(audioKind) + "\n").getBytes(StandardCharsets.UTF_8));
    onMade.run();
    return id;
  }

  /** Store a finished PNG. Returns its new id. */
  public synchronized String register(byte[] png, String label, long nowMs) throws IOException {
    if (png.length < 8 || png.length > MAX_BYTES
        || !Arrays.equals(Arrays.copyOf(png, 8), SafExportWriter.PNG_SIGNATURE)) {
      throw new IOException("Not a PNG.");
    }
    if (!root.isDirectory() && !root.mkdirs()) throw new IOException("No catalog dir.");
    String id = String.format("g%013d-%s", nowMs, UUID.randomUUID().toString().substring(0, 8));
    String sha = SafExportWriter.sha256(png);
    String clean = SafExportWriter.cleanLabel(label);
    atomicWrite(new File(root, id + ".png"), png);
    atomicWrite(new File(root, id + ".meta"),
        (sha + "\n" + nowMs + "\n" + clean + "\n").getBytes(StandardCharsets.UTF_8));
    onMade.run();
    return id;
  }

  /** Newest first, at most [limit]. */
  public synchronized List<Entry> list(int limit) {
    List<Entry> out = new ArrayList<>();
    String[] names = root.list();
    if (names == null) return out;
    Arrays.sort(names);
    for (int i = names.length - 1; i >= 0 && out.size() < limit; i--) {
      if (!names[i].endsWith(".meta")) continue;
      Entry e = meta(names[i].substring(0, names[i].length() - 5));
      if (e != null) out.add(e);
    }
    return out;
  }

  /** Remove from the catalog (the owner's exported copies are untouched). */
  public synchronized boolean forget(String id) {
    if (!ID.matcher(id).matches()) return false;
    boolean a = new File(root, id + ".png").delete() || new File(root, id + ".wav").delete();
    boolean b = new File(root, id + ".meta").delete();
    return a || b;
  }

  /** A new name for one entry (its bytes and version stay the same). */
  public synchronized boolean rename(String id, String label) throws IOException {
    Entry e = meta(id);
    if (e == null) return false;
    atomicWrite(new File(root, id + ".meta"), (e.contentVersion + "\n" + e.createdAtMs + "\n"
        + SafExportWriter.cleanLabel(label) + "\n" + e.audioKind + "\n").getBytes(StandardCharsets.UTF_8));
    return true;
  }

  /** The item's saved name, or null when it is gone or has none. */
  public synchronized String label(String id) {
    if (id == null || !ID.matcher(id).matches()) return null;
    Entry e = meta(id);
    return e == null ? null : e.label;
  }

  @Override
  public synchronized SafExportWriter.Artifact current(String id) {
    if (id == null || !ID.matcher(id).matches()) return null;
    Entry e = meta(id);
    File f = new File(root, id + ".png");
    String mime = "image/png";
    if (!f.isFile()) {
      f = new File(root, id + ".wav");
      mime = "audio/wav";
    }
    if (e == null || !f.isFile() || f.length() > MAX_BYTES) return null;
    try {
      byte[] bytes = Files.readAllBytes(f.toPath());
      String now = SafExportWriter.sha256(bytes);
      return new SafExportWriter.Artifact(id, now.equals(e.contentVersion) ? e.contentVersion : now,
          mime, bytes);
    } catch (IOException ex) {
      return null;
    }
  }

  private static String knownAudioKind(String raw) {
    return "sound".equals(raw) || "song".equals(raw) ? raw : "";
  }

  /** Version-bound classification; never infer an older item's kind from its title. */
  public synchronized String audioKind(String id, String version) {
    if (id == null || !ID.matcher(id).matches()) return "";
    Entry e = meta(id);
    if (e == null || !new File(root, id + ".wav").isFile()
        || (version != null && !version.equals(e.contentVersion))) return "";
    return e.audioKind;
  }

  private Entry meta(String id) {
    if (!ID.matcher(id).matches()) return null;
    try {
      String[] lines = new String(Files.readAllBytes(new File(root, id + ".meta").toPath()),
          StandardCharsets.UTF_8).split("\n", -1);
      if (lines.length < 3 || lines[0].length() != 64) return null;
      return new Entry(id, lines[0], lines[2], Long.parseLong(lines[1]),
          lines.length > 3 ? knownAudioKind(lines[3]) : "");
    } catch (IOException | RuntimeException ex) {
      return null;
    }
  }

  private static void atomicWrite(File target, byte[] data) throws IOException {
    File tmp = new File(target.getPath() + ".tmp");
    Files.write(tmp.toPath(), data);
    try {
      Files.move(tmp.toPath(), target.toPath(), StandardCopyOption.ATOMIC_MOVE);
    } catch (AtomicMoveNotSupportedException e) {
      Files.move(tmp.toPath(), target.toPath(), StandardCopyOption.REPLACE_EXISTING);
    }
  }
}
