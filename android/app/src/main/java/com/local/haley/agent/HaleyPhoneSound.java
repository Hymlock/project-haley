package com.local.haley.agent;

import android.content.ContentResolver;
import android.content.ContentValues;
import android.content.Context;
import android.media.RingtoneManager;
import android.net.Uri;
import android.os.Build;
import android.os.Environment;
import android.provider.MediaStore;
import android.provider.Settings;
import java.io.OutputStream;

/**
 * Sets a generated sound as the phone's ringtone, alarm or notification sound (owner switch
 * "Ringtone and alarm sounds", off by default; every change is reviewed on screen first).
 * The WAV is copied into the shared Ringtones/Alarms/Notifications folder through MediaStore, so
 * the system sound pickers list it too, then made the default with RingtoneManager. Android only
 * lets apps change the default after the owner grants "Modify system settings".
 */
final class HaleyPhoneSound {
    private HaleyPhoneSound() {}

    static boolean validType(String type) {
        return "ringtone".equals(type) || "alarm".equals(type) || "notification".equals(type);
    }

    static boolean canWrite(Context context) {
        return Settings.System.canWrite(context);
    }

    /** OK, NEEDS_WRITE_SETTINGS, UNSUPPORTED (Android 9 and older) or FAILED. */
    static String install(Context context, byte[] wav, String name, String type) {
        if (!validType(type) || wav == null || wav.length < 44) return "FAILED";
        if (!canWrite(context)) return "NEEDS_WRITE_SETTINGS";
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return "UNSUPPORTED";
        ContentResolver resolver = context.getContentResolver();
        String folder = switch (type) {
            case "alarm" -> Environment.DIRECTORY_ALARMS;
            case "notification" -> Environment.DIRECTORY_NOTIFICATIONS;
            default -> Environment.DIRECTORY_RINGTONES;
        };
        ContentValues values = new ContentValues();
        values.put(MediaStore.Audio.Media.DISPLAY_NAME, name + ".wav");
        values.put(MediaStore.Audio.Media.TITLE, name);
        values.put(MediaStore.Audio.Media.MIME_TYPE, "audio/wav");
        values.put(MediaStore.Audio.Media.RELATIVE_PATH, folder + "/Haley");
        values.put(MediaStore.Audio.Media.IS_RINGTONE, "ringtone".equals(type));
        values.put(MediaStore.Audio.Media.IS_ALARM, "alarm".equals(type));
        values.put(MediaStore.Audio.Media.IS_NOTIFICATION, "notification".equals(type));
        values.put(MediaStore.Audio.Media.IS_MUSIC, false);
        values.put(MediaStore.Audio.Media.IS_PENDING, 1);
        Uri uri = resolver.insert(MediaStore.Audio.Media.EXTERNAL_CONTENT_URI, values);
        if (uri == null) return "FAILED";
        try (OutputStream out = resolver.openOutputStream(uri)) {
            if (out == null) throw new java.io.IOException("no stream");
            out.write(wav);
        } catch (Exception e) {
            resolver.delete(uri, null, null);
            return "FAILED";
        }
        ContentValues done = new ContentValues();
        done.put(MediaStore.Audio.Media.IS_PENDING, 0);
        resolver.update(uri, done, null, null);
        int which = switch (type) {
            case "alarm" -> RingtoneManager.TYPE_ALARM;
            case "notification" -> RingtoneManager.TYPE_NOTIFICATION;
            default -> RingtoneManager.TYPE_RINGTONE;
        };
        try {
            RingtoneManager.setActualDefaultRingtoneUri(context, which, uri);
        } catch (SecurityException e) {
            return "NEEDS_WRITE_SETTINGS";
        }
        Uri now = RingtoneManager.getActualDefaultRingtoneUri(context, which);
        return uri.equals(now) ? "OK" : "FAILED";
    }
}
