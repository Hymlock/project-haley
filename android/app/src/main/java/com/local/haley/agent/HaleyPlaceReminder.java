package com.local.haley.agent;

import android.Manifest;
import android.app.KeyguardManager;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.content.pm.PackageManager;
import android.location.Location;
import android.location.LocationManager;
import android.net.Uri;
import android.os.Build;
import android.os.CancellationSignal;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.util.Base64;

import com.local.haley.agent.memory.AndroidKeystoreAead;
import com.local.haley.agent.memory.SealedMemoryStore;
import com.privateagent.private_agent.R;
import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodChannel;

import org.json.JSONArray;
import org.json.JSONObject;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicReference;
import java.util.concurrent.ExecutorService;

/** Owner-local one-shot arrival reminders. Android delivers to this private
 * receiver even without the Flutter screen. A reminder is not an executable
 * workflow: the task text only appears in the local notification. */
public final class HaleyPlaceReminder extends BroadcastReceiver {
    private static final String PREFS = "haley_place_reminders";
    private static final String CHANNEL = "haley_place_reminders";
    private static final String ARRIVAL = "haley.place_reminder.ARRIVAL";
    private static final byte[] AAD = "haley-place-reminders-v1".getBytes(StandardCharsets.UTF_8);
    private static final int MAX = 20, NOTICE = 7321;
    private static final ExecutorService WORK = Executors.newSingleThreadExecutor();
    private static final Handler MAIN = new Handler(Looper.getMainLooper());

    public static void register(Context context, BinaryMessenger messenger) {
        Context c = context.getApplicationContext();
        new MethodChannel(messenger, "haley/place_reminders").setMethodCallHandler((call, result) -> {
            if (!List.of("arm", "list", "cancel").contains(call.method)) {
                result.notImplemented();
                return;
            }
            WORK.execute(() -> {
                Object reply = "unavailable";
                try {
                    if (!unlocked(c)) reply = "locked";
                    else if ("arm".equals(call.method)) {
                        reply = arm(c, call.argument("name"), call.argument("task"), call.argument("lat"), call.argument("lon"));
                    } else if ("list".equals(call.method)) reply = visible(c);
                    else reply = cancel(c, call.argument("id"));
                } catch (Exception stopped) { /* No success without durable state. */ }
                final Object answer = reply;
                MAIN.post(() -> result.success("list".equals(call.method) && !unlocked(c) ? "locked" : answer));
            });
        });
        WORK.execute(() -> {
            try { recover(c, false); } catch (Exception unavailable) { /* no reenrollment on a bad ledger */ }
        });
    }

    @Override public void onReceive(Context context, Intent intent) {
        final String action = intent.getAction();
        if (!ARRIVAL.equals(action) && !Intent.ACTION_BOOT_COMPLETED.equals(action)
                && !Intent.ACTION_MY_PACKAGE_REPLACED.equals(action)) return;
        final Context c = context.getApplicationContext();
        final PendingResult pending = goAsync();
        WORK.execute(() -> {
            try {
                if (ARRIVAL.equals(action)) reached(c, intent);
                else recover(c, true);
            } catch (Exception unavailable) { /* leave the durable row for recovery */ }
            finally { pending.finish(); }
        });
    }

    private static boolean unlocked(Context c) {
        KeyguardManager guard = c.getSystemService(KeyguardManager.class);
        return guard != null && !guard.isDeviceLocked() && !guard.isKeyguardLocked();
    }

    private static boolean hasLocation(Context c) {
        LocationManager lm = c.getSystemService(LocationManager.class);
        if (lm == null || (Build.VERSION.SDK_INT >= 28 && !lm.isLocationEnabled())) return false;
        return c.checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED
                && (Build.VERSION.SDK_INT < 29 || c.checkSelfPermission(Manifest.permission.ACCESS_BACKGROUND_LOCATION)
                        == PackageManager.PERMISSION_GRANTED);
    }

    private static NotificationManager notifications(Context c) {
        NotificationManager nm = c.getSystemService(NotificationManager.class);
        if (nm == null || !nm.areNotificationsEnabled()) return null;
        if (nm.getNotificationChannel(CHANNEL) == null) {
            NotificationChannel channel = new NotificationChannel(CHANNEL, "Location reminders", NotificationManager.IMPORTANCE_DEFAULT);
            channel.setLockscreenVisibility(Notification.VISIBILITY_PRIVATE);
            nm.createNotificationChannel(channel);
        }
        NotificationChannel channel = nm.getNotificationChannel(CHANNEL);
        return channel == null || channel.getImportance() == NotificationManager.IMPORTANCE_NONE ? null : nm;
    }

    private static SharedPreferences prefs(Context c) { return c.getSharedPreferences(PREFS, Context.MODE_PRIVATE); }

    private static SealedMemoryStore.Aead cipher() throws Exception {
        return AndroidKeystoreAead.getOrCreate("haley.place.reminders.v1", false);
    }

    private static JSONArray read(Context c) throws Exception {
        String sealed = prefs(c).getString("v1", null);
        if (sealed == null) return new JSONArray();
        return new JSONArray(new String(cipher().open(Base64.decode(sealed, Base64.NO_WRAP), AAD), StandardCharsets.UTF_8));
    }

    private static void save(Context c, JSONArray rows) throws Exception {
        byte[] sealed = cipher().seal(rows.toString().getBytes(StandardCharsets.UTF_8), AAD);
        if (!prefs(c).edit().putString("v1", Base64.encodeToString(sealed, Base64.NO_WRAP)).commit())
            throw new IllegalStateException("reminder ledger not committed");
    }

    private static JSONArray without(JSONArray rows, JSONObject skip) throws Exception {
        JSONArray next = new JSONArray();
        for (int i = 0; i < rows.length(); i++) if (rows.getJSONObject(i) != skip) next.put(rows.getJSONObject(i));
        return next;
    }

    private static JSONObject find(JSONArray rows, String id) throws Exception {
        for (int i = 0; i < rows.length(); i++) {
            JSONObject row = rows.getJSONObject(i);
            if (id.equals(row.getString("id"))) return row;
        }
        return null;
    }

    private static List<Map<String, String>> visible(Context c) throws Exception {
        JSONArray rows = read(c);
        List<Map<String, String>> out = new ArrayList<>();
        for (int i = 0; i < rows.length(); i++) {
            JSONObject row = rows.getJSONObject(i);
            out.add(Map.of("id", row.getString("id"), "name", row.getString("name"),
                    "task", row.getString("task"), "phase", row.getString("phase")));
        }
        return out;
    }

    private static LocationManager manager(Context c) { return c.getSystemService(LocationManager.class); }

    private static PendingIntent pending(Context c, JSONObject row, boolean create) throws Exception {
        final Intent i = new Intent(c, HaleyPlaceReminder.class).setAction(ARRIVAL)
                .setData(new Uri.Builder().scheme("haley-place-reminder").authority("arrival")
                        .appendPath(row.getString("id")).appendPath(row.getString("epoch")).build());
        int flags = (create ? PendingIntent.FLAG_UPDATE_CURRENT : PendingIntent.FLAG_NO_CREATE)
                | (Build.VERSION.SDK_INT >= 31 ? PendingIntent.FLAG_MUTABLE : 0);
        return PendingIntent.getBroadcast(c, 0, i, flags);
    }

    private static void drop(Context c, JSONObject row) throws Exception {
        PendingIntent pending = pending(c, row, false);
        if (pending == null) return;
        try {
            LocationManager lm = manager(c);
            if (lm != null) lm.removeProximityAlert(pending);
        } catch (SecurityException missingPermission) {
            // The ledger still controls whether any callback is allowed.
        } finally {
            pending.cancel();
        }
    }

    private static void subscribe(Context c, JSONObject row) throws Exception {
        if (!hasLocation(c)) throw new SecurityException("location off");
        manager(c).addProximityAlert(row.getDouble("lat"), row.getDouble("lon"),
                HaleyContextWatch.RADIUS_M, -1, pending(c, row, true));
    }

    private static Boolean inside(Context c, double lat, double lon) {
        LocationManager lm = manager(c);
        long now = SystemClock.elapsedRealtimeNanos();
        long newest = 0;
        Boolean inside = null;
        for (String provider : lm.getProviders(true)) {
            Location fix = lm.getLastKnownLocation(provider);
            if (fix == null || !fix.hasAccuracy() || fix.getElapsedRealtimeNanos() <= newest) continue;
            float[] d = new float[1];
            Location.distanceBetween(fix.getLatitude(), fix.getLongitude(), lat, lon, d);
            Boolean found = HaleyContextWatch.placeBaseline(d[0], fix.getAccuracy(), fix.getElapsedRealtimeNanos(), now);
            if (found != null) {
                newest = fix.getElapsedRealtimeNanos();
                inside = found;
            }
        }
        return inside;
    }

    /** Try one bounded device GPS fix when a cached observation is not enough. */
    private static Boolean initialInside(Context c, double lat, double lon) {
        Boolean cached = inside(c, lat, lon);
        if (cached != null || Build.VERSION.SDK_INT < 30) return cached;
        LocationManager lm = manager(c);
        if (!lm.isProviderEnabled(LocationManager.GPS_PROVIDER)) return null;
        AtomicReference<Location> latest = new AtomicReference<>();
        CountDownLatch done = new CountDownLatch(1);
        CancellationSignal stop = new CancellationSignal();
        try {
            lm.getCurrentLocation(LocationManager.GPS_PROVIDER, stop, Runnable::run,
                    fix -> { latest.set(fix); done.countDown(); });
            if (!done.await(2400, TimeUnit.MILLISECONDS)) return null;
            Location fix = latest.get();
            if (fix == null || !fix.hasAccuracy()) return null;
            float[] d = new float[1];
            Location.distanceBetween(fix.getLatitude(), fix.getLongitude(), lat, lon, d);
            return HaleyContextWatch.placeBaseline(d[0], fix.getAccuracy(),
                    fix.getElapsedRealtimeNanos(), SystemClock.elapsedRealtimeNanos());
        } catch (InterruptedException interrupted) {
            Thread.currentThread().interrupt();
            return null;
        } finally { stop.cancel(); }
    }

    private static boolean currentPlace(Context c, String name, double lat, double lon) throws Exception {
        byte[] saved = HaleySensorRecord.store(c).getBlob("places");
        if (saved == null) return false;
        JSONArray list = new JSONArray(new String(saved, StandardCharsets.UTF_8));
        int named = 0;
        boolean same = false;
        for (int i = 0; i < list.length(); i++) {
            JSONObject place = list.optJSONObject(i);
            if (place == null || !name.equalsIgnoreCase(place.optString("name"))) continue;
            named++;
            same |= HaleyPlaceReminderProof.samePlace(name, lat, lon, place.optString("name"),
                    place.optDouble("lat"), place.optDouble("lon"));
        }
        return named == 1 && same;
    }

    private static boolean currentPlace(Context c, JSONObject row) throws Exception {
        return currentPlace(c, row.getString("name"), row.getDouble("lat"), row.getDouble("lon"));
    }

    /** Called only after the new named-place list was durably written. */
    static void placesChanged(Context c) {
        WORK.execute(() -> {
            try { recover(c, false); } catch (Exception unavailable) { /* delivery rechecks the sealed place */ }
        });
    }

    private static String arm(Context c, String name, String task, Number lat, Number lon) throws Exception {
        if (name == null || name.isBlank() || name.length() > 80 || task == null || task.isBlank() || task.length() > 280
                || lat == null || lon == null || !Double.isFinite(lat.doubleValue()) || !Double.isFinite(lon.doubleValue())
                || Math.abs(lat.doubleValue()) > 90 || Math.abs(lon.doubleValue()) > 180) return "unavailable";
        if (!hasLocation(c)) return "needs_location";
        if (notifications(c) == null) return "needs_notifications";
        if (!currentPlace(c, name, lat.doubleValue(), lon.doubleValue())) return "place_changed";
        JSONArray rows = read(c);
        for (int i = 0; i < rows.length(); i++) {
            JSONObject old = rows.getJSONObject(i);
            if ("armed".equals(old.getString("phase")) && name.equalsIgnoreCase(old.getString("name"))
                    && task.equalsIgnoreCase(old.getString("task")) && lat.doubleValue() == old.getDouble("lat")
                    && lon.doubleValue() == old.getDouble("lon") && pending(c, old, false) != null) return "already_armed";
        }
        if (rows.length() >= MAX) return "full";
        Boolean here = initialInside(c, lat.doubleValue(), lon.doubleValue());
        if (here == null) return "no_fix";
        if (!unlocked(c)) return "locked";
        if (!currentPlace(c, name, lat.doubleValue(), lon.doubleValue())) return "place_changed";
        JSONObject row = new JSONObject().put("id", UUID.randomUUID().toString()).put("epoch", UUID.randomUUID().toString())
                .put("name", name).put("task", task).put("lat", lat.doubleValue()).put("lon", lon.doubleValue())
                .put("outside", !here).put("phase", "armed");
        // Receiver work is serialized behind this call. Before the durable
        // write an orphaned intent has no authorization to display a notice.
        try {
            subscribe(c, row);
            rows.put(row);
            save(c, rows);
            return "armed";
        } catch (Exception notArmed) {
            drop(c, row);
            return "unavailable";
        }
    }

    private static String cancel(Context c, String id) throws Exception {
        JSONArray rows = read(c);
        JSONObject row = id == null ? null : find(rows, id);
        if (row == null) return "missing";
        save(c, without(rows, row));
        drop(c, row);
        return "canceled";
    }

    private static void reached(Context c, Intent i) throws Exception {
        if (!hasLocation(c) || !i.hasExtra(LocationManager.KEY_PROXIMITY_ENTERING) || i.getData() == null) return;
        List<String> path = i.getData().getPathSegments();
        if (path.size() != 2) return;
        JSONArray rows = read(c);
        JSONObject row = find(rows, path.get(0));
        if (row == null || !"armed".equals(row.getString("phase")) || !path.get(1).equals(row.getString("epoch"))) return;
        if (!currentPlace(c, row)) {
            row.put("phase", "place_changed");
            save(c, rows);
            drop(c, row);
            return;
        }
        boolean entering = i.getBooleanExtra(LocationManager.KEY_PROXIMITY_ENTERING, false);
        NotificationManager nm = entering && row.getBoolean("outside") ? notifications(c) : null;
        HaleyPlaceReminderProof.Edge next = HaleyPlaceReminderProof.edge(row.getString("phase"),
                row.getString("epoch"), path.get(1), row.getBoolean("outside"), entering, nm != null);
        if (next == HaleyPlaceReminderProof.Edge.IGNORE) return;
        if (next == HaleyPlaceReminderProof.Edge.LEFT) {
            row.put("outside", true);
            save(c, rows);
            return;
        }
        if (next == HaleyPlaceReminderProof.Edge.BLOCKED) {
            row.put("phase", "blocked");
            save(c, rows);
            drop(c, row);
            return;
        }

        // A successful commit claims this one event before posting; after an
        // interrupted post, never send a possibly duplicate reminder.
        row.put("phase", "posting");
        save(c, rows);
        String tag = "place-reminder:" + row.getString("id");
        Notification publicVersion = new Notification.Builder(c, CHANNEL)
                .setSmallIcon(R.drawable.ic_haley).setContentTitle("A Haley reminder").build();
        Notification.Builder note = new Notification.Builder(c, CHANNEL)
                .setSmallIcon(R.drawable.ic_haley).setContentTitle("Location reminder")
                .setContentText(row.getString("task")).setVisibility(Notification.VISIBILITY_PRIVATE)
                .setPublicVersion(publicVersion).setCategory(Notification.CATEGORY_REMINDER)
                .setAutoCancel(true).setOnlyAlertOnce(true);
        Intent open = HaleyScreen.intent(c);
        if (open != null) note.setContentIntent(PendingIntent.getActivity(c, 0, open,
                PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE));
        try {
            if (!currentPlace(c, row)) {
                row.put("phase", "place_changed");
                save(c, rows);
                return;
            }
            // Enrollment and the original location event do not authorize a
            // delayed delivery after either grant has been withdrawn.
            if (!hasLocation(c)) {
                row.put("phase", "location_blocked");
                save(c, rows);
                return;
            }
            NotificationManager currentNotifications = notifications(c);
            if (currentNotifications == null) {
                row.put("phase", "blocked");
                save(c, rows);
                return;
            }
            currentNotifications.notify(tag, NOTICE, note.build());
            for (android.service.notification.StatusBarNotification n : currentNotifications.getActiveNotifications()) {
                if (tag.equals(n.getTag()) && n.getId() == NOTICE) {
                    save(c, without(rows, row));
                    return;
                }
            }
        } finally { drop(c, row); }
    }

    private static void recover(Context c, boolean reboot) throws Exception {
        JSONArray rows = read(c);
        for (int i = 0; i < rows.length(); i++) {
            JSONObject row = rows.getJSONObject(i);
            if (!"armed".equals(row.getString("phase"))) continue;
            if (!currentPlace(c, row)) {
                row.put("phase", "place_changed");
                save(c, rows);
                drop(c, row);
                continue;
            }
            if (!hasLocation(c) || (!reboot && pending(c, row, false) != null)) continue;
            // A reboot is not an arrival: a fresh precise fix says where the phone is. Without one,
            // where it was before the restart stands, so an owner who was away still gets the reminder
            // on the next arrival (review Dec 30, #10: it was taken as "inside" and the arrival was
            // lost). Someone who was already there stays there, and nothing is claimed.
            drop(c, row);
            Boolean here = inside(c, row.getDouble("lat"), row.getDouble("lon"));
            boolean outside = here != null ? !here : row.optBoolean("outside", false);
            row.put("epoch", UUID.randomUUID().toString()).put("outside", outside);
            save(c, rows);
            try {
                subscribe(c, row);
            } catch (Exception notResumed) {
                // No fake receipt. A later open can re-enroll this row if Android allows it.
                drop(c, row);
            }
        }
    }
}
