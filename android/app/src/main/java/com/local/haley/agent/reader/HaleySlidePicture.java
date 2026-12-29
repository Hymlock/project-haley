package com.local.haley.agent.reader;

import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.util.zip.ZipEntry;
import java.util.zip.ZipInputStream;

/**
 * The first slide's picture for a presentation card, taken from the picture the file itself
 * carries (PowerPoint and LibreOffice store one: docProps/thumbnail.jpeg, or Thumbnails/
 * thumbnail.png in ODF files). Null when the file has none or it cannot be read; the card then
 * shows the slide's text as before. Nothing is rendered or sent anywhere.
 */
public final class HaleySlidePicture {
    private static final int MAX_PICTURE = 8 * 1024 * 1024;
    private HaleySlidePicture() {}

    public static Bitmap from(byte[] file, int maxWidth) {
        if (file == null) return null;
        try (ZipInputStream zip = new ZipInputStream(new java.io.ByteArrayInputStream(file))) {
            for (ZipEntry e; (e = zip.getNextEntry()) != null; ) {
                String n = e.getName().toLowerCase(java.util.Locale.ROOT);
                if (!n.equals("docprops/thumbnail.jpeg") && !n.equals("docprops/thumbnail.jpg")
                        && !n.equals("docprops/thumbnail.png") && !n.equals("thumbnails/thumbnail.png")) continue;
                byte[] pic = read(zip);
                if (pic == null) return null;
                BitmapFactory.Options size = new BitmapFactory.Options();
                size.inJustDecodeBounds = true;
                BitmapFactory.decodeByteArray(pic, 0, pic.length, size);
                if (size.outWidth <= 0 || size.outHeight <= 0) return null;
                BitmapFactory.Options o = new BitmapFactory.Options();
                o.inSampleSize = 1;
                int width = Math.max(1, Math.min(1024, maxWidth));
                o.inPreferredConfig = Bitmap.Config.ARGB_8888;
                while (Math.ceil((double) size.outWidth / o.inSampleSize) > width
                        || Math.ceil((double) size.outHeight / o.inSampleSize) > 1440) {
                    if (o.inSampleSize >= (1 << 29)) return null;
                    o.inSampleSize *= 2;
                }
                return BitmapFactory.decodeByteArray(pic, 0, pic.length, o);
            }
        } catch (IOException | RuntimeException unreadable) { /* the card keeps the text */ }
        return null;
    }

    private static byte[] read(InputStream in) throws IOException {
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        byte[] buf = new byte[16384];
        for (int n; (n = in.read(buf)) > 0; ) {
            out.write(buf, 0, n);
            if (out.size() > MAX_PICTURE) return null;
        }
        return out.toByteArray();
    }
}
