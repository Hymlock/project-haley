package com.local.haley.agent;

import android.app.Activity;
import android.app.KeyguardManager;
import android.content.Context;
import android.content.Intent;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.provider.MediaStore;
import android.widget.Toast;

import java.util.ArrayList;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.function.Consumer;
import java.util.regex.Pattern;

/**
 * Photos, videos and songs on the phone into Android's own trash (kept there for 30 days), after the
 * owner's spoken yes in Haley and Android's own question on top of it. Nothing here deletes for good.
 */
public final class HaleyMediaTrash {
    private HaleyMediaTrash() { }

    static final int MOST = 50;
    private static final Pattern OURS = Pattern.compile("^content://media/external/(?:images|video|audio)/media/\\d+$");
    /** The one question that may be up. Its number goes with the screen that asks it, so an older one can never answer for it. */
    private static final class Attempt {
        final long id;
        final Consumer<Map<String, Object>> done;
        Attempt(long id, Consumer<Map<String, Object>> done) { this.id = id; this.done = done; }
    }
    private static Attempt open;
    private static long openedAt;
    private static long last = System.currentTimeMillis();

    private static boolean unlocked(Context c) {
        KeyguardManager k = c.getSystemService(KeyguardManager.class);
        return k != null && !k.isDeviceLocked() && !k.isKeyguardLocked();
    }

    /** Why it cannot be asked now, or null. */
    private static String refused(Context c, List<String> uris, List<String> names) {
        if (Build.VERSION.SDK_INT < 30) return "UNSUPPORTED";
        if (!unlocked(c)) return "LOCKED";
        if (uris == null || uris.isEmpty() || uris.size() > MOST) return "FAILED";
        if (names == null || names.size() != uris.size()) return "FAILED";
        for (String u : uris) if (u == null || !OURS.matcher(u).matches()) return "FAILED";
        if (new HashSet<>(uris).size() != uris.size()) return "FAILED";
        for (String stamp : names) if (stamp == null || stamp.isEmpty()) return "CHANGED";
        return null;
    }

    /**
     * Asks Android; done gets {status, gone: [uris]}. Main thread. [names]: what [stamp] gave for each
     * when it was shown; one that is something else now is not touched. OK: seen in the trash. LEFT:
     * Android did it and they are out of the library, but its trash could not be looked into.
     * Also DECLINED, LOCKED, GONE, CHANGED, BUSY, UNSURE, UNSUPPORTED, FAILED.
     */
    public static void ask(Context c, List<String> uris, List<String> names, Consumer<Map<String, Object>> done) {
        Context app = c.getApplicationContext();
        start(c, uris, names, false, out -> {
            // "Undo" brings back exactly what went, with Android asking again.
            if (out.get("gone") instanceof List<?> gone && !gone.isEmpty()) {
                List<String> went = new ArrayList<>();
                for (Object u : gone) went.add(String.valueOf(u));
                remember(app, went);
            }
            done.accept(out);
        });
    }

    private static void remember(Context app, List<String> went) {
        HaleyUndoLog.ONE.did("phone", null, HaleyUndoLog.TRASH, told -> {
            if (!unlocked(app)) { told.accept(HaleyUndoLog.told(HaleyUndoLog.FAILED, "Unlock your phone first.")); return; }
            Map<String, Object> out = new HashMap<>(HaleyUndoLog.told(HaleyUndoLog.DONE, "Android will ask you now."));
            out.put("launch", "media-untrash");
            out.put("uris", new ArrayList<>(went));
            told.accept(out);
        });
    }

    /** Out of Android's trash again, after Android's own question. done gets {status: OK, DECLINED, UNSURE, ...}. */
    public static void back(Context c, List<String> uris, Consumer<Map<String, Object>> done) {
        Context app = c.getApplicationContext();
        start(c, uris, uris, true, out -> {
            if (!"OK".equals(out.get("status")) && uris != null) remember(app, uris); // still there to undo
            done.accept(out);
        });
    }

    private static void start(Context c, List<String> uris, List<String> names, boolean back, Consumer<Map<String, Object>> done) {
        String no = refused(c, uris, names);
        // One question at a time; an abandoned one gives way after two minutes and is never heard again.
        if (no == null && open != null && android.os.SystemClock.elapsedRealtime() - openedAt < 120_000) no = "BUSY";
        if (no != null) { done.accept(Map.of("status", no)); return; }
        if (open != null) finish(open.id, Map.of("status", "DECLINED"));
        final long id = ++last;
        open = new Attempt(id, done);
        openedAt = android.os.SystemClock.elapsedRealtime();
        try {
            c.startActivity(new Intent(c, Ask.class).putStringArrayListExtra("uris", new ArrayList<>(uris))
                    .putStringArrayListExtra("names", new ArrayList<>(names)).putExtra("attempt", id).putExtra("back", back)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_MULTIPLE_TASK));
        } catch (RuntimeException blocked) { finish(id, Map.of("status", "FAILED")); }
    }

    private static void finish(long id, Map<String, Object> out) {
        Attempt a = open;
        if (a == null || a.id != id) return;
        open = null;
        a.done.accept(out);
    }

    /** Which item this is, beyond its number and name: a different one under the same name does not match. */
    public static String stamp(Context c, String uri) {
        if (Build.VERSION.SDK_INT < 30) return null;
        try { return now(c, uri); } catch (RuntimeException unreadable) { return null; }
    }

    /** The item as it is now in the library (a trashed one is left out), or null when it is not there. */
    private static String now(Context c, String uri) {
        try (android.database.Cursor q = c.getContentResolver().query(Uri.parse(uri),
                new String[] {MediaStore.MediaColumns.DISPLAY_NAME, MediaStore.MediaColumns.DATE_ADDED,
                        MediaStore.MediaColumns.GENERATION_ADDED, MediaStore.MediaColumns.SIZE,
                        MediaStore.MediaColumns.GENERATION_MODIFIED, MediaStore.MediaColumns.DATE_MODIFIED}, null, null, null)) {
            if (q == null) throw new IllegalStateException("no answer");
            return q.moveToFirst() ? q.getString(0) + "|" + q.getLong(1) + "|" + q.getLong(2) + "|" + q.getLong(3)
                    + "|" + q.getLong(4) + "|" + q.getLong(5) : null;
        }
    }

    /** Android shows it as in the trash. False also when it does not let us look. */
    private static boolean inTrash(Context c, String uri) {
        Bundle only = new Bundle();
        only.putInt(MediaStore.QUERY_ARG_MATCH_TRASHED, MediaStore.MATCH_ONLY);
        try (android.database.Cursor q = c.getContentResolver().query(Uri.parse(uri),
                new String[] {MediaStore.MediaColumns.IS_TRASHED}, only, null)) {
            return q != null && q.moveToFirst() && q.getInt(0) == 1;
        } catch (RuntimeException unreadable) { return false; }
    }

    /** The whole library can be read: only then does a missing item mean it left. */
    private static boolean reads(Context c, String uri) {
        String need = uri.contains("/video/") ? "VIDEO" : uri.contains("/audio/") ? "AUDIO" : "IMAGES";
        String p = Build.VERSION.SDK_INT >= 33 ? "android.permission.READ_MEDIA_" + need : "android.permission.READ_EXTERNAL_STORAGE";
        return c.checkSelfPermission(p) == android.content.pm.PackageManager.PERMISSION_GRANTED;
    }

    /** Android's own question, over whatever is in front. */
    public static final class Ask extends Activity {
        private ArrayList<String> uris;
        private long attempt;
        private boolean told;

        @Override protected void onCreate(Bundle saved) {
            super.onCreate(saved);
            attempt = getIntent().getLongExtra("attempt", -1);
            uris = saved == null ? getIntent().getStringArrayListExtra("uris") : saved.getStringArrayList("uris");
            if (saved != null) return; // the question is still up
            List<String> names = getIntent().getStringArrayListExtra("names");
            if (open == null || open.id != attempt) { finish(); return; }
            String no = refused(this, uris, names);
            if (no != null) { tell(Map.of("status", no)); return; }
            try {
                ArrayList<String> there = new ArrayList<>();
                if (getIntent().getBooleanExtra("back", false)) there.addAll(uris);
                else for (int i = 0; i < uris.size(); i++) {
                    String now = now(this, uris.get(i));
                    if (now == null) { tell(Map.of("status", "CHANGED")); return; }
                    // Not the one she showed: nothing at all is asked for.
                    if (!now.equals(names.get(i))) { tell(Map.of("status", "CHANGED")); return; }
                    there.add(uris.get(i));
                }
                if (there.isEmpty()) { tell(Map.of("status", "GONE")); return; }
                uris = there;
                List<Uri> items = new ArrayList<>();
                for (String u : there) items.add(Uri.parse(u));
                if (!unlocked(this)) { tell(Map.of("status", "LOCKED")); return; }
                startIntentSenderForResult(MediaStore.createTrashRequest(getContentResolver(), items,
                                !getIntent().getBooleanExtra("back", false)).getIntentSender(),
                        1, null, 0, 0, 0);
            } catch (Exception failed) { tell(Map.of("status", "FAILED")); }
        }

        @Override protected void onSaveInstanceState(Bundle out) {
            super.onSaveInstanceState(out);
            out.putStringArrayList("uris", uris);
        }

        @Override protected void onActivityResult(int request, int code, Intent data) {
            super.onActivityResult(request, code, data);
            if (request != 1) return;
            if (open == null || open.id != attempt || uris == null) { finish(); return; }
            if (code != RESULT_OK) { tell(Map.of("status", "DECLINED")); return; }
            if (getIntent().getBooleanExtra("back", false)) {
                int here = 0;
                for (String u : uris) try { if (now(this, u) != null) here++; } catch (RuntimeException unreadable) { }
                tell(Map.of("status", here == uris.size() ? "OK" : "UNSURE"));
                return;
            }
            // What the library says now, not what was asked for.
            List<String> gone = new ArrayList<>();
            boolean seen = true;
            for (String u : uris) {
                if (inTrash(this, u)) { gone.add(u); continue; }
                seen = false;
                try { if (reads(this, u) && now(this, u) == null) gone.add(u); } catch (RuntimeException unreadable) { }
            }
            Map<String, Object> out = new HashMap<>();
            out.put("status", gone.isEmpty() ? "UNSURE" : seen ? "OK" : "LEFT");
            out.put("gone", gone);
            tell(out);
        }

        private void tell(Map<String, Object> out) {
            told = true;
            HaleyDiagnostics.init(this);
            HaleyDiagnostics.line("media trash " + out.get("status") + " asked=" + (uris == null ? 0 : uris.size())
                    + " gone=" + (out.get("gone") instanceof List<?> g ? g.size() : 0));
            HaleyMediaTrash.finish(attempt, out);
            finish();
        }

        @Override protected void onDestroy() {
            if (isFinishing() && !told) HaleyMediaTrash.finish(attempt, Map.of("status", "DECLINED"));
            super.onDestroy();
        }
    }

    /** The wake panel stepped aside for Android's question about bringing them back. */
    static void backFromPanel(Context c, List<String> uris) {
        Context app = c.getApplicationContext();
        back(app, uris, out -> Toast.makeText(app, switch (String.valueOf(out.get("status"))) {
            case "OK" -> uris.size() == 1 ? "It is back from the trash" : "They are back from the trash";
            case "DECLINED" -> "Left in the trash";
            case "BUSY" -> "Android is still asking about the last ones";
            default -> "Haley could not check that it came back. Look in your gallery's trash.";
        }, Toast.LENGTH_LONG).show());
    }

    /** From the wake panel, which has stepped aside by the time Android asks: the result is a short notice. */
    static void askFromPanel(Context c, List<String> uris, List<String> names) {
        Context app = c.getApplicationContext();
        ask(app, uris, names, out -> {
            String status = String.valueOf(out.get("status"));
            int n = out.get("gone") instanceof List<?> g ? g.size() : 0;
            Toast.makeText(app, switch (status) {
                case "OK" -> "Haley moved " + n + (n == 1 ? " item" : " items") + " to the trash";
                case "LEFT" -> "Android took " + n + (n == 1 ? " item" : " items") + " out of your library";
                case "DECLINED" -> "Nothing was deleted";
                case "CHANGED" -> "Nothing was deleted: one of them has changed since Haley showed it";
                case "BUSY" -> "Android is still asking about the last ones";
                case "UNSURE" -> "Haley could not check whether they went to the trash";
                default -> "Nothing was deleted. Android did not allow it.";
            }, Toast.LENGTH_LONG).show();
            com.privateagent.private_agent.HaleyMediaLibrary.trashed(out);
        });
    }
}
