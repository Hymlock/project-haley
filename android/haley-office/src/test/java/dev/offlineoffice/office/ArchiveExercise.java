package dev.offlineoffice.office;

import java.io.File;
import java.nio.file.Files;

/** Host exercise for OfficeAssetArchive (seq676): not an Android test. */
public final class ArchiveExercise {
    public static void main(String[] args) throws Exception {
        File source = new File(args[0]);
        File cache = new File(args[1]);
        File first = OfficeAssetArchive.forPackage(source, cache, 1000L);
        System.out.println("built " + first.getName() + " " + first.length());

        File reused = OfficeAssetArchive.forPackage(source, cache, 2000L);
        if (!reused.equals(first)) throw new AssertionError("second call did not reuse");
        System.out.println("reuse-ok (update-time no longer keys the cache)");

        // Damage the cached archive in place: reuse must NOT hand it back.
        byte[] damaged = Files.readAllBytes(first.toPath());
        damaged[damaged.length / 2] ^= 0x5A;
        Files.write(first.toPath(), damaged);
        File rebuilt = OfficeAssetArchive.forPackage(source, cache, 3000L);
        // Compare entry content, not raw bytes: zip entry timestamps make
        // a rebuilt archive byte-different while its content is identical.
        if (!OfficeAssetArchive.fingerprint(rebuilt)
                .equals(OfficeAssetArchive.fingerprint(first))) {
            throw new AssertionError("damaged cache was not rebuilt to the original content");
        }
        System.out.println("damaged-cache-rebuilt-ok");

        // Drop only the receipt: identity is unproven, so it rebuilds too.
        File receipt = new File(first.getParentFile(), first.getName() + ".receipt");
        Files.delete(receipt.toPath());
        File reproven = OfficeAssetArchive.forPackage(source, cache, 4000L);
        if (!OfficeAssetArchive.fingerprint(reproven)
                .equals(OfficeAssetArchive.fingerprint(first))) {
            throw new AssertionError("missing-receipt rebuild diverged");
        }
        System.out.println("missing-receipt-rebuilt-ok");
        System.out.println("ALL ARCHIVE EXERCISES PASS");
    }
}
