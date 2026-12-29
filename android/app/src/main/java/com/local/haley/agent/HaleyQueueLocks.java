package com.local.haley.agent;

import android.content.Context;
import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodChannel;

import java.io.File;
import java.io.IOException;
import java.io.RandomAccessFile;
import java.nio.channels.FileLock;
import java.util.HashMap;
import java.util.UUID;

/** Same process registry for both engines, with an OS lock that dies with the process. */
public final class HaleyQueueLocks {
    private record Held(String token, RandomAccessFile handle, FileLock lock) {}
    private static final HashMap<String, Held> held = new HashMap<>();
    private static final String incarnation = UUID.randomUUID().toString();

    private HaleyQueueLocks() {}

    public static void register(Context context, BinaryMessenger messenger) {
        File dir = new File(context.getApplicationContext().getFilesDir(), "haley-jobs");
        new MethodChannel(messenger, "haley/queue_locks").setMethodCallHandler((call, result) -> {
            if ("incarnation".equals(call.method)) { result.success(incarnation); return; }
            // The queue's own folder, the one these locks live in (both engines, no plugin needed).
            if ("directory".equals(call.method)) { result.success(dir.getAbsolutePath()); return; }
            String name = call.argument("name");
            if (name == null || !name.matches("[a-z][a-z0-9_-]{0,48}")) {
                result.error("bad_lock_name", "Invalid queue lock name.", null);
                return;
            }
            try {
                if ("acquire".equals(call.method)) result.success(acquire(dir, name));
                else if ("release".equals(call.method)) result.success(release(name, call.argument("token")));
                else result.notImplemented();
            } catch (IOException e) {
                result.error("lock_io", "Could not access the queue lock.", null);
            }
        });
    }

    private static synchronized String acquire(File dir, String name) throws IOException {
        if (held.containsKey(name)) return null;
        if (!dir.isDirectory() && !dir.mkdirs() && !dir.isDirectory()) throw new IOException("queue dir");
        RandomAccessFile handle = new RandomAccessFile(new File(dir, name + ".oslock"), "rw");
        boolean keep = false;
        try {
            FileLock lock = handle.getChannel().tryLock();
            if (lock == null) return null;
            String token = UUID.randomUUID().toString();
            held.put(name, new Held(token, handle, lock));
            keep = true;
            return token;
        } finally {
            if (!keep) handle.close();
        }
    }

    private static synchronized boolean release(String name, String token) throws IOException {
        Held current = held.get(name);
        if (current == null || !current.token.equals(token)) return false;
        try {
            current.lock.release();
        } finally {
            held.remove(name);
            current.handle.close();
        }
        return true;
    }
}
