import com.local.haley.agent.export.WavFormat;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;

/** Runs as a plain Java host check (no Android runtime or real audio required). */
public final class WavDurationCheck {
  private static void tag(ByteBuffer b, String t) {
    b.put(t.getBytes(StandardCharsets.US_ASCII));
  }

  private static byte[] wav(int rate, int data, boolean junk) {
    ByteBuffer b = ByteBuffer.allocate(44 + (junk ? 12 : 0) + data).order(ByteOrder.LITTLE_ENDIAN);
    tag(b, "RIFF"); b.putInt(b.capacity() - 8); tag(b, "WAVE");
    if (junk) { tag(b, "JUNK"); b.putInt(3); b.put(new byte[4]); }
    tag(b, "fmt "); b.putInt(16);
    b.putShort((short) 1).putShort((short) 1).putInt(8000).putInt(rate);
    b.putShort((short) 2).putShort((short) 16);
    tag(b, "data"); b.putInt(data);
    return b.array();
  }

  private static void check(long actual, long expected) {
    if (actual != expected) throw new AssertionError(actual + " != " + expected);
  }

  public static void main(String[] args) {
    check(WavFormat.durationMillis(wav(16000, 24000, false)), 1500);
    check(WavFormat.durationMillis(wav(16000, 24000, true)), 1500);
    check(WavFormat.durationMillis(wav(0, 8000, false)), -1);
    check(WavFormat.durationMillis(Arrays.copyOf(wav(16000, 8000, true), 49)), -1);
    check(WavFormat.durationMillis(null), -1);
    System.out.println("5 WAV duration checks passed");
  }
}