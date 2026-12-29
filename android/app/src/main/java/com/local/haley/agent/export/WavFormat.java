package com.local.haley.agent.export;

/** Bounded RIFF/WAVE structural validation. This does not decode audio. */
public final class WavFormat {
  public static final int MAX_BYTES = 64 * 1024 * 1024;
  private static final int MAX_CHUNKS = 4096;

  private WavFormat() {}

  public static boolean isWav(byte[] bytes) {
    if (bytes == null || bytes.length < 44 || bytes.length > MAX_BYTES
        || !tag(bytes, 0, "RIFF") || !tag(bytes, 8, "WAVE")) return false;
    long limit = 8L + u32(bytes, 4);
    if (limit != bytes.length) return false;
    boolean haveFmt = false, haveData = false;
    int offset = 12, chunks = 0;
    while (offset < limit) {
      if (offset + 8L > limit || ++chunks > MAX_CHUNKS) return false;
      long size = u32(bytes, offset + 4);
      long next = offset + 8L + size + (size & 1L);
      if (next > limit) return false;
      if (tag(bytes, offset, "fmt ")) {
        if (haveFmt || size < 16) return false;
        haveFmt = true;
      } else if (tag(bytes, offset, "data")) {
        if (!haveFmt || haveData || size == 0) return false;
        haveData = true;
      }
      offset = (int) next;
    }
    return haveFmt && haveData;
  }

  /** Duration of a structurally valid WAV using its actual data chunk, not a presumed 44-byte header. */
  public static long durationMillis(byte[] bytes) {
    if (!isWav(bytes)) return -1L;
    long rate = 0L;
    for (int off = 12; off < bytes.length; ) {
      long size = u32(bytes, off + 4);
      if (tag(bytes, off, "fmt ")) rate = u32(bytes, off + 16);
      if (tag(bytes, off, "data")) return rate == 0 ? -1L : size * 1000L / rate;
      off = (int) (off + 8L + size + (size & 1L));
    }
    return -1L;
  }

  /**
   * Loudest level of each of {@code bars} equal slices of a PCM WAV (8, 16, 24 or 32-bit
   * integer, or 32-bit float), each 0 to 1, scaled so the loudest slice is 1. Null when the
   * sound is not a WAV it can read. Reads only the bytes it was given.
   */
  public static float[] peaks(byte[] bytes, int bars) {
    if (bars <= 0 || !isWav(bytes)) return null;
    int format = 0, channels = 0, bits = 0, dataOff = -1;
    long dataSize = 0;
    for (int off = 12; off + 8 <= bytes.length; ) {
      long size = u32(bytes, off + 4);
      if (tag(bytes, off, "fmt ")) {
        format = (bytes[off + 8] & 0xff) | (bytes[off + 9] & 0xff) << 8;
        channels = (bytes[off + 10] & 0xff) | (bytes[off + 11] & 0xff) << 8;
        bits = (bytes[off + 22] & 0xff) | (bytes[off + 23] & 0xff) << 8;
        if (format == 0xFFFE && size >= 26) format = (bytes[off + 32] & 0xff) | (bytes[off + 33] & 0xff) << 8;
      }
      if (tag(bytes, off, "data")) { dataOff = off + 8; dataSize = size; break; }
      off = (int) (off + 8L + size + (size & 1L));
    }
    boolean pcm = format == 1 && (bits == 8 || bits == 16 || bits == 24 || bits == 32);
    boolean flt = format == 3 && bits == 32;
    if (dataOff < 0 || channels <= 0 || (!pcm && !flt)) return null;
    int step = bits / 8 * channels;
    long frames = Math.min(dataSize, bytes.length - (long) dataOff) / step;
    if (frames <= 0) return null;
    float[] out = new float[bars];
    float top = 0f;
    // At most about 64 frames looked at per bar slice step, so a long song stays quick.
    for (int b = 0; b < bars; b++) {
      long from = frames * b / bars, to = Math.max(from + 1, frames * (b + 1) / bars);
      long stride = Math.max(1, (to - from) / 256);
      float peak = 0f;
      for (long f = from; f < to; f += stride) {
        int at = (int) (dataOff + f * step);
        float v;
        if (flt) v = Math.abs(Float.intBitsToFloat((int) u32(bytes, at)));
        else if (bits == 8) v = Math.abs(((bytes[at] & 0xff) - 128) / 128f);
        else if (bits == 16) v = Math.abs((short) ((bytes[at] & 0xff) | bytes[at + 1] << 8) / 32768f);
        else if (bits == 24) v = Math.abs(((bytes[at] & 0xff) | (bytes[at + 1] & 0xff) << 8 | bytes[at + 2] << 16) / 8388608f);
        else v = Math.abs((int) u32(bytes, at) / 2147483648f);
        if (v > peak) peak = v;
      }
      out[b] = Math.min(1f, peak);
      if (out[b] > top) top = out[b];
    }
    if (top > 0f) for (int b = 0; b < bars; b++) out[b] /= top;
    return out;
  }

  private static boolean tag(byte[] bytes, int offset, String tag) {
    for (int i = 0; i < 4; i++) if (bytes[offset + i] != tag.charAt(i)) return false;
    return true;
  }

  private static long u32(byte[] bytes, int off) {
    return (bytes[off] & 0xffL) | ((bytes[off + 1] & 0xffL) << 8)
        | ((bytes[off + 2] & 0xffL) << 16) | ((bytes[off + 3] & 0xffL) << 24);
  }
}
