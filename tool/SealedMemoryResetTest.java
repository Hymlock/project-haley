package com.local.haley.agent.memory;

import java.io.File;
import java.nio.file.Files;
import javax.crypto.spec.SecretKeySpec;

/** Host check: a damaged memory is set aside, a working one is really deleted (javac with android.jar). */
public final class SealedMemoryResetTest {
    static void check(boolean ok, String what) { if (!ok) { System.out.println("FAIL " + what); System.exit(1); } }

    public static void main(String[] a) throws Exception {
        File dir = Files.createTempDirectory("haley-memory").toFile();
        SealedMemoryStore.Aead key = new SealedMemoryStore.JcaAesGcm(new SecretKeySpec(new byte[32], "AES"));
        SealedMemoryStore store = new SealedMemoryStore(dir, "t", key);
        check(store.commit(0, "one").status == SealedMemoryStore.Status.OK, "saved");
        File file = null;
        for (File f : dir.listFiles()) if (f.length() > 20) file = f;
        File aside = new File(file.getPath() + ".damaged");
        byte[] bytes = Files.readAllBytes(file.toPath());
        bytes[bytes.length - 1] ^= 1;
        Files.write(file.toPath(), bytes);
        check(store.load().status == SealedMemoryStore.Status.UNREADABLE, "damaged");
        check(store.reset().status == SealedMemoryStore.Status.EMPTY, "reset");
        check(java.util.Arrays.equals(Files.readAllBytes(aside.toPath()), bytes), "the damaged file is kept as it was");
        check(store.commit(0, "two").status == SealedMemoryStore.Status.OK && "two".equals(store.load().payload), "works again");
        check(store.reset().status == SealedMemoryStore.Status.EMPTY && !file.exists() && !aside.exists(), "a working memory is really deleted");
        for (File f : dir.listFiles()) f.delete();
        dir.delete();
        System.out.println("PASS");
    }
}
