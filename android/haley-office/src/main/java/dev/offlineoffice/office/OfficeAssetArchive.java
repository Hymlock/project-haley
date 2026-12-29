// SPDX-License-Identifier: GPL-3.0-or-later
package dev.offlineoffice.office;

import java.io.BufferedOutputStream;
import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.nio.file.Files;
import java.nio.file.StandardCopyOption;
import java.util.Enumeration;
import java.util.HashSet;
import java.util.Set;
import java.util.zip.ZipEntry;
import java.util.zip.ZipFile;
import java.util.zip.ZipOutputStream;

/** Supplies LibreOffice's signed-int APK reader with a bounded local archive. */
final class OfficeAssetArchive {
    private static final long MAX_ASSET_BYTES = 256L * 1024 * 1024;
    private static final int MAX_ENTRIES = 8192;

    private OfficeAssetArchive() {}

    static File forPackage(File source, File codeCache, long lastUpdateTime) throws IOException {
        return forPackage(source, codeCache, lastUpdateTime, false);
    }

    /**
     * {@code alwaysBounded} is for 32-bit processes: the engine maps the whole archive it is given
     * in one piece, and a 32-bit address space may have no gap the size of the APK, so they
     * always get the small archive of Office files instead.
     */
    static File forPackage(File source, File codeCache, long lastUpdateTime, boolean alwaysBounded)
            throws IOException {
        if (!source.isFile() || source.length() <= 0) {
            throw new IOException("Office cannot find the installed application package.");
        }
        if (!alwaysBounded && source.length() <= Integer.MAX_VALUE) return source;
        File dir = new File(codeCache, "office-bootstrap");
        if (!dir.isDirectory() && !dir.mkdirs()) {
            throw new IOException("Office could not prepare its private resource folder.");
        }
        // Release hardening: the cache is named by a stable
        // fingerprint of the SELECTED source entries (name, size, CRC), not
        // by update time + length, so a same-length different artifact can
        // never be mistaken for this one. A single receipt file pairs that
        // fingerprint with the finished archive's SHA-256 and length; reuse
        // requires the receipt to match a fresh hash of the archive, so a
        // damaged cached archive is rebuilt instead of reaching native.
        String fingerprint = fingerprint(source);
        File archive = new File(dir, "v2-" + fingerprint.substring(0, 24) + ".zip");
        File receipt = new File(dir, archive.getName() + ".receipt");
        if (isUsable(archive) && receiptMatches(archive, receipt, fingerprint)) return archive;
        File temp = new File(dir, "preparing.zip");
        try {
            writeAssets(source, temp);
            if (!isUsable(temp)) throw new IOException("Office resources were incomplete.");
            Files.move(temp.toPath(), archive.toPath(), StandardCopyOption.ATOMIC_MOVE,
                    StandardCopyOption.REPLACE_EXISTING);
            writeReceipt(archive, receipt, fingerprint);
            return archive;
        } finally {
            Files.deleteIfExists(temp.toPath());
        }
    }

    /** Stable identity of the selected Office assets in [source]. */
    static String fingerprint(File source) throws IOException {
        java.security.MessageDigest digest = sha256();
        long total = 0;
        int count = 0;
        java.util.TreeMap<String, long[]> selected = new java.util.TreeMap<>();
        try (ZipFile installed = new ZipFile(source)) {
            Enumeration<? extends ZipEntry> entries = installed.entries();
            while (entries.hasMoreElements()) {
                ZipEntry entry = entries.nextElement();
                if (officeRoot(entry.getName()) == null || entry.isDirectory()) continue;
                selected.put(entry.getName(), new long[] {entry.getSize(), entry.getCrc()});
            }
        }
        for (var entry : selected.entrySet()) {
            digest.update(entry.getKey().getBytes(java.nio.charset.StandardCharsets.UTF_8));
            digest.update((byte) 0);
            digest.update(java.nio.ByteBuffer.allocate(16)
                    .putLong(entry.getValue()[0]).putLong(entry.getValue()[1]).array());
            total += entry.getValue()[0];
            count++;
        }
        digest.update(java.nio.ByteBuffer.allocate(16).putLong(total).putLong(count).array());
        return hex(digest.digest());
    }

    // Android API note (seq688): java.nio.file.Files.readString/writeString
    // are NOT present in Android's SDK metadata — use write/readAllBytes.
    private static final int MAX_RECEIPT_BYTES = 256;

    private static boolean receiptMatches(File archive, File receipt, String fingerprint)
            throws IOException {
        if (!receipt.isFile() || receipt.length() > MAX_RECEIPT_BYTES) return false;
        String text = new String(Files.readAllBytes(receipt.toPath()),
                java.nio.charset.StandardCharsets.UTF_8).trim();
        String[] parts = text.split(" ");
        if (parts.length != 3 || !parts[0].equals(fingerprint)) return false;
        if (!parts[2].equals(Long.toString(archive.length()))) return false;
        return parts[1].equals(sha256Hex(archive));
    }

    private static void writeReceipt(File archive, File receipt, String fingerprint)
            throws IOException {
        String line = fingerprint + " " + sha256Hex(archive) + " " + archive.length() + "\n";
        File temp = new File(receipt.getParentFile(), "receipt.tmp");
        try {
            Files.write(temp.toPath(),
                    line.getBytes(java.nio.charset.StandardCharsets.UTF_8));
            Files.move(temp.toPath(), receipt.toPath(), StandardCopyOption.ATOMIC_MOVE,
                    StandardCopyOption.REPLACE_EXISTING);
        } finally {
            Files.deleteIfExists(temp.toPath());
        }
    }

    private static java.security.MessageDigest sha256() {
        try {
            return java.security.MessageDigest.getInstance("SHA-256");
        } catch (java.security.NoSuchAlgorithmException e) {
            throw new IllegalStateException(e);
        }
    }

    private static String sha256Hex(File file) throws IOException {
        java.security.MessageDigest digest = sha256();
        byte[] buffer = new byte[64 * 1024];
        try (InputStream in = Files.newInputStream(file.toPath())) {
            int count;
            while ((count = in.read(buffer)) != -1) digest.update(buffer, 0, count);
        }
        return hex(digest.digest());
    }

    private static String hex(byte[] bytes) {
        StringBuilder out = new StringBuilder(bytes.length * 2);
        for (byte b : bytes) out.append(Character.forDigit(b >> 4 & 15, 16))
                .append(Character.forDigit(b & 15, 16));
        return out.toString();
    }

    private static boolean isUsable(File archive) {
        if (!archive.isFile() || archive.length() <= 0 || archive.length() > MAX_ASSET_BYTES) {
            return false;
        }
        try (ZipFile zip = new ZipFile(archive)) {
            Set<String> roots = new HashSet<>();
            Enumeration<? extends ZipEntry> entries = zip.entries();
            while (entries.hasMoreElements()) {
                ZipEntry entry = entries.nextElement();
                String root = officeRoot(entry.getName());
                if (root == null || entry.getMethod() != ZipEntry.STORED) return false;
                roots.add(root);
            }
            return zip.size() <= MAX_ENTRIES && roots.size() == 5;
        } catch (IOException corrupt) {
            return false;
        }
    }

    static void writeAssets(File source, File destination) throws IOException {
        try (ZipFile installed = new ZipFile(source);
             FileOutputStream output = new FileOutputStream(destination);
             ZipOutputStream zip = new ZipOutputStream(new BufferedOutputStream(output))) {
            long total = 0;
            Set<String> names = new HashSet<>();
            Set<String> roots = new HashSet<>();
            byte[] buffer = new byte[64 * 1024];
            Enumeration<? extends ZipEntry> entries = installed.entries();
            while (entries.hasMoreElements()) {
                ZipEntry from = entries.nextElement();
                String path = from.getName();
                String root = officeRoot(path);
                if (root == null || from.isDirectory()) continue;
                if (!names.add(path) || names.size() > MAX_ENTRIES ||
                        from.getSize() < 0 || from.getSize() > MAX_ASSET_BYTES - total) {
                    throw new IOException("Office resource bundle exceeds its expected inventory.");
                }
                roots.add(root);
                total += from.getSize();
                ZipEntry to = new ZipEntry(path);
                // LibreOffice's Android native file API memory-maps ZIP_STORED entries.
                to.setMethod(ZipEntry.STORED);
                to.setSize(from.getSize());
                to.setCompressedSize(from.getSize());
                to.setCrc(from.getCrc());
                zip.putNextEntry(to);
                try (InputStream in = installed.getInputStream(from)) {
                    long remaining = from.getSize();
                    int count;
                    while ((count = in.read(buffer)) != -1) {
                        if (count > remaining) throw new IOException("Office resource size changed.");
                        zip.write(buffer, 0, count);
                        remaining -= count;
                    }
                    if (remaining != 0) throw new IOException("Office resource was truncated.");
                }
                zip.closeEntry();
            }
            if (roots.size() != 5) throw new IOException("Required Office resources are missing.");
            zip.finish();
            zip.flush();
            output.getFD().sync();
        }
    }

    private static String officeRoot(String name) {
        if (name.equals("assets/license.html")) return "license";
        if (name.indexOf('\\') >= 0 || name.contains("//")) return null;
        for (String part : name.split("/")) {
            if (part.equals(".") || part.equals("..")) return null;
        }
        for (String root : new String[] {"dist", "program", "share", "unpack"}) {
            if (name.startsWith("assets/" + root + "/")) return root;
        }
        return null;
    }
}