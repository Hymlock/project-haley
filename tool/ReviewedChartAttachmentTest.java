import com.local.haley.agent.share.DraftHandoff;
import com.local.haley.agent.share.ReviewedChartAttachment;
import java.nio.ByteBuffer;
import java.security.MessageDigest;
import java.util.Arrays;
import java.util.Base64;
import java.util.HexFormat;

public final class ReviewedChartAttachmentTest {
  private static int passed;
  private static void check(boolean ok, String why) {
    if (!ok) throw new AssertionError(why);
    passed++;
  }
  private static String digest(byte[] data) throws Exception {
    return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(data));
  }
  public static void main(String[] args) throws Exception {
    final byte[] sample = Base64.getDecoder().decode(
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aB5sAAAAASUVORK5CYII=");
    String sha = digest(sample);
    final boolean[] current = {true};
    var a = ReviewedChartAttachment.create(sample, sha, () -> current[0]);
    check(a != null && a.entry().mimeType.equals("image/png")
        && a.entry().displayName.equals("Reviewed chart.png"), "One typed chart artifact");
    check(a.entry().sha256.equals(sha), "Exact SHA");
    byte[] copy = sample.clone();
    sample[0] = 0;
    check(Arrays.equals(copy, a.open(a.entry().id).readAllBytes()), "Caller cannot mutate review");
    check(a.current("different") == null, "No fallback attachment");
    check(ReviewedChartAttachment.create(sample, digest(sample), () -> true) == null, "Valid digest cannot bless a non-PNG");
    check(ReviewedChartAttachment.create(copy, "0".repeat(64), () -> true) == null, "Mismatched digest rejected");
    check(ReviewedChartAttachment.create(new byte[(int)DraftHandoff.MAX_BYTES + 1], sha, () -> true) == null, "Oversized data refused");
    byte[] badDimensions = copy.clone();
    ByteBuffer.wrap(badDimensions).putInt(16, 100000);
    check(ReviewedChartAttachment.create(badDimensions, digest(badDimensions), () -> true) == null, "Unbounded dimensions refused");
    current[0] = false;
    check(a.current(a.entry().id) == null, "Source must still be live");
    try { a.open(a.entry().id); throw new AssertionError("A stale source opened"); }
    catch (java.io.IOException expected) { passed++; }
    System.out.println("Reviewed chart attachment: " + passed + " checks passed.");
  }
}
