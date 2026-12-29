import com.local.haley.agent.memory.SealedMemoryStore;
import com.local.haley.agent.memory.SealedPageStore;
import java.io.File;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import javax.crypto.spec.SecretKeySpec;

/** Host check for SealedPageStore (JDK only): round trip, no plaintext on disk, name binding, lock, leftovers. */
public final class SealedPageStoreCheck {
  static void check(boolean ok, String what) {
    if (!ok) throw new AssertionError(what);
    System.out.println("ok  " + what);
  }

  public static void main(String[] a) throws Exception {
    File dir = Files.createTempDirectory("pages").toFile();
    SealedMemoryStore.Aead aead = new SealedMemoryStore.JcaAesGcm(new SecretKeySpec(new byte[32], "AES"));
    SealedPageStore store = new SealedPageStore(dir, "owner", aead);
    String t = store.acquire(1000);
    check(t != null, "the writer lease is taken");
    SealedPageStore second = new SealedPageStore(dir, "owner", aead);
    check(second.acquire(50) == null, "a second instance cannot take the lease meanwhile");
    boolean barred = false;
    try { second.write("bogus-token", "p0123456789ab", new byte[1]); } catch (java.io.IOException e) { barred = true; }
    check(barred, "writing without the lease is refused");
    byte[] text = "[{\"id\":\"r1\",\"u\":\"blue lagoon é\"}]".getBytes(StandardCharsets.UTF_8);
    store.write(t, "p0123456789ab", text);
    check(java.util.Arrays.equals(store.read("p0123456789ab"), text), "a page reads back exactly");
    String disk = new String(Files.readAllBytes(new File(dir, "p0123456789ab.page").toPath()), StandardCharsets.ISO_8859_1);
    check(!disk.contains("lagoon"), "no plaintext on disk");
    check(store.read("pffffffffffff") == null, "a missing page reads as null");
    Files.copy(new File(dir, "p0123456789ab.page").toPath(), new File(dir, "manifest.page").toPath());
    boolean refused = false;
    try { store.read("manifest"); } catch (java.io.IOException e) { refused = true; }
    check(refused, "a page copied onto another name does not open");
    SealedPageStore other = new SealedPageStore(dir, "someone-else", aead);
    refused = false;
    try { other.read("p0123456789ab"); } catch (java.io.IOException e) { refused = true; }
    check(refused, "a page from another store does not open");
    refused = false;
    try { store.write(t, "../escape", text); } catch (java.io.IOException e) { refused = true; }
    check(refused, "names outside the page pattern are refused");
    new File(dir, "p111111111111.page.tmp").createNewFile();
    check(!store.list(t).contains("p111111111111") && !new File(dir, "p111111111111.page.tmp").exists(), "leftover temp files are cleaned");
    store.deviceLocked = () -> true;
    refused = false;
    try { store.read("p0123456789ab"); } catch (SealedPageStore.Locked e) { refused = true; }
    check(refused, "locked device refuses without reading");
    store.deviceLocked = () -> false;
    store.delete(t, "p0123456789ab");
    store.release(t);
    check(second.acquire(50) != null, "the lease passes on after release");
    check(store.read("p0123456789ab") == null, "delete removes the page");
    for (File f : dir.listFiles()) f.delete();
    dir.delete();
    System.out.println("PASS");
  }
}
