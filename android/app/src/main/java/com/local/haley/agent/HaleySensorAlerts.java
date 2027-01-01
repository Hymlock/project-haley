package com.local.haley.agent;

import android.Manifest;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.Context;
import android.content.pm.PackageManager;
import android.os.Build;
import android.content.Intent;
import android.content.SharedPreferences;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

import java.util.ArrayList;
import java.util.HashMap;
import java.util.HashSet;
import java.util.Iterator;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;

/**
 * "Tell me if my battery goes over 42 degrees": the owner's own alerts on sensor readings. They are
 * kept and watched here, on the phone side, so one works from the card, from the Sensors page and
 * with no Haley screen open, and it comes as a notification. The level rules are HaleyContextWatch's.
 * An alert is {id, key, label, unit, over or under, holdSec, coolMin, on}.
 */
public final class HaleySensorAlerts {
    private HaleySensorAlerts() {}

    static final String MINE = "alert:";
    private static final String CHANNEL = "haley_sensor_alerts";
    private static final int MOST = 30;

    private static SharedPreferences kept(Context c) { return c.getSharedPreferences("haley_sensor_alerts", Context.MODE_PRIVATE); }

    static synchronized List<Map<String, Object>> list(Context c) {
        List<Map<String, Object>> out = new ArrayList<>();
        try {
            JSONArray all = new JSONArray(kept(c).getString("list", "[]"));
            for (int i = 0; i < all.length(); i++) {
                JSONObject o = all.getJSONObject(i);
                Map<String, Object> m = new HashMap<>();
                for (Iterator<String> k = o.keys(); k.hasNext(); ) { String n = k.next(); m.put(n, o.get(n)); }
                out.add(m);
            }
        } catch (JSONException damaged) {
            out.clear();
        }
        return out;
    }

    /** The whole list at once, so an undo puts back exactly what was there. False: not kept. */
    static synchronized boolean save(Context c, List<?> list) {
        JSONArray all = new JSONArray();
        Set<String> ids = new HashSet<>();
        for (Object o : list) {
            if (!(o instanceof Map) || all.length() >= MOST) return false;
            Map<?, ?> m = (Map<?, ?>) o;
            if (!(m.get("id") instanceof String) || !(m.get("key") instanceof String)
                    || !(m.get("over") instanceof Number) && !(m.get("under") instanceof Number)) return false;
            ids.add((String) m.get("id"));
            all.put(new JSONObject(m));
        }
        SharedPreferences.Editor e = kept(c).edit().putString("list", all.toString());
        for (String k : kept(c).getAll().keySet()) {
            int at = k.indexOf('.');
            if (at > 0 && !ids.contains(k.substring(at + 1))) e.remove(k);
        }
        return e.commit();
    }

    static boolean any(Context c) {
        for (Map<String, Object> a : list(c)) if (!Boolean.FALSE.equals(a.get("on"))) return true;
        return false;
    }

    /** Whether the reading was last past the level; null before the first look. Kept, because the
     *  phone may have closed Haley between two rounds. */
    static Boolean was(Context c, String id) {
        SharedPreferences p = kept(c);
        return p.contains("past." + id) ? (Boolean) p.getBoolean("past." + id, false) : null;
    }

    static void is(Context c, String id, boolean past) { kept(c).edit().putBoolean("past." + id, past).apply(); }

    static synchronized void resetBaseline(Context c, String key) {
        SharedPreferences.Editor e = kept(c).edit();
        for (Map<String, Object> rule : list(c)) {
            if (key.equals(rule.get("key")) || key.equals(rule.get("gate"))) {
                e.remove("past." + rule.get("id"));
            }
        }
        e.apply();
    }

    static boolean mayShow(Context c) {
        NotificationManager nm = c.getSystemService(NotificationManager.class);
        if (nm == null || !nm.areNotificationsEnabled()) return false;
        NotificationChannel ch = nm.getNotificationChannel(CHANNEL);
        return ch == null || ch.getImportance() != NotificationManager.IMPORTANCE_NONE;
    }

    static String number(double v) {
        if (Math.abs(v) >= 100) return String.valueOf(Math.round(v));
        String s = String.format(Locale.US, Math.abs(v) >= 10 ? "%.1f" : "%.2f", v);
        return s.replaceAll("\\.?0+$", "");
    }

    private static String with(double v, Object unit) {
        String u = unit instanceof String ? (String) unit : "";
        return number(v) + (u.isEmpty() || u.equals("%") || u.startsWith("°") ? u : " " + u);
    }

    /** The reading has just passed the level and stayed there as long as was asked. */
    static void fired(Context c, String id, double value) {
        for (Map<String, Object> a : list(c)) {
            if (!id.equals(a.get("id")) || Boolean.FALSE.equals(a.get("on"))) continue;
            long now = System.currentTimeMillis();
            long cool = (a.get("coolMin") instanceof Number ? Math.max(1, ((Number) a.get("coolMin")).longValue()) : 15) * 60_000L;
            long last = kept(c).getLong("told." + id, 0);
            if (now >= last && now - last < cool) return;
            kept(c).edit().putLong("told." + id, now).apply();
            boolean over = a.get("over") instanceof Number;
            double at = ((Number) (over ? a.get("over") : a.get("under"))).doubleValue();
            NotificationManager nm = c.getSystemService(NotificationManager.class);
            if (nm == null) return;
            if (nm.getNotificationChannel(CHANNEL) == null) {
                NotificationChannel ch = new NotificationChannel(CHANNEL, "Sensor alerts", NotificationManager.IMPORTANCE_HIGH);
                ch.setDescription("What you asked Haley to tell you about a sensor reading");
                nm.createNotificationChannel(ch);
            }
            Intent open = HaleyScreen.intent(c);
            boolean sound = String.valueOf(a.get("key")).startsWith("sound_");
            Notification.Builder note = new Notification.Builder(c, CHANNEL)
                    .setSmallIcon(com.privateagent.private_agent.R.drawable.ic_haley)
                    .setContentTitle(sound ? "Possible sound: " + a.get("label") : a.get("label") + " is " + (over ? "over " : "under ") + with(at, a.get("unit")))
                    .setContentText(sound ? "I may have heard this nearby. No audio was saved." : "It reads " + with(value, a.get("unit")) + ". You asked me to tell you.")
                    .setCategory(Notification.CATEGORY_REMINDER)
                    .setAutoCancel(true);
            if (open != null) note.setContentIntent(PendingIntent.getActivity(c, 7311, open, PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT));
            try { nm.notify("sensor:" + id, 7311, note.build()); } catch (RuntimeException refused) { }
            return;
        }
    }

    static String blocked(Context c, String name, String number) {
        if (name == null || name.isBlank() || number == null || number.isBlank())
            return "Fall check is off. Choose a contact with a mobile number.";
        if (!HaleyBackgroundWakeService.listening())
            return "Fall check needs background listening. Turn on wake listening in Settings first.";
        if (c.checkSelfPermission(Manifest.permission.SEND_SMS) != PackageManager.PERMISSION_GRANTED)
            return "Fall check needs Text permission. Allow Text in Permissions.";
        if (c.checkSelfPermission(Manifest.permission.READ_CONTACTS) != PackageManager.PERMISSION_GRANTED)
            return "Fall check needs Contacts permission. Allow Contacts in Permissions.";
        android.net.Uri uri = android.provider.ContactsContract.CommonDataKinds.Phone.CONTENT_URI;
        String display = android.provider.ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME;
        String phone = android.provider.ContactsContract.CommonDataKinds.Phone.NUMBER;
        try (android.database.Cursor rows = c.getContentResolver().query(uri,
                new String[]{phone},display+" = ?",new String[]{name},null)) {
            if (rows != null) while (rows.moveToNext()) {
                String actual = rows.getString(0);
                if (actual != null && !android.telephony.PhoneNumberUtils.normalizeNumber(number).isEmpty()
                        && android.telephony.PhoneNumberUtils.normalizeNumber(number).equals(
                            android.telephony.PhoneNumberUtils.normalizeNumber(actual))) return null;
            }
        } catch (RuntimeException denied) { /* Do not trust a cached name alone. */ }
        return "I could not verify the fall contact. Choose the contact again.";
    }

    public static final class Answer extends android.content.BroadcastReceiver {
        @Override public void onReceive(Context c, Intent i) {
            if ("haley.fall.SENT".equals(i.getAction())) {
                if (getResultCode() != android.app.Activity.RESULT_OK)
                    failure(c,"Fall check text not sent. Check your phone service and Text permission.");
            } else if ("haley.fall.OK".equals(i.getAction()) && i.getData() != null) {
                HaleyContextWatch.fallOk(i.getData().getLastPathSegment());
            }
        }
    }

    private static Notification.Builder notice(Context c) {
        NotificationManager nm = c.getSystemService(NotificationManager.class);
        nm.createNotificationChannel(new NotificationChannel(CHANNEL,"Sensor alerts",NotificationManager.IMPORTANCE_HIGH));
        return new Notification.Builder(c,CHANNEL)
            .setSmallIcon(com.privateagent.private_agent.R.drawable.ic_haley)
            .setCategory(Notification.CATEGORY_ALARM);
    }

    static boolean fallAsk(Context c, String token) {
        try {
            if (!mayShow(c)) return false;
            Intent answer = new Intent(c,Answer.class).setAction("haley.fall.OK")
                .setData(android.net.Uri.parse("haley://fall/"+token));
            PendingIntent ok = PendingIntent.getBroadcast(c,7312,answer,PendingIntent.FLAG_IMMUTABLE);
            Notification note = notice(c).setContentTitle("Are you okay?")
                .setContentText("Possible fall. Tap to cancel the text within one minute.")
                .setVisibility(Notification.VISIBILITY_PUBLIC).setOngoing(true)
                .setWhen(System.currentTimeMillis()+60_000).setUsesChronometer(true).setChronometerCountDown(true)
                .setContentIntent(ok).setDeleteIntent(ok)
                .addAction(new Notification.Action.Builder(null,"I'm OK",ok).build()).build();
            c.getSystemService(NotificationManager.class).notify("sensor:fall",7312,note);
            return true;
        } catch (RuntimeException refused) { return false; }
    }

    static void failure(Context c, String reason) {
        c.getSharedPreferences("haley_sensor_alerts",0).edit().putString("fallFailure",reason).apply();
        try {
            c.getSystemService(NotificationManager.class).notify("sensor:fall",7314,
                notice(c).setContentTitle("Fall check needs attention").setContentText(reason)
                .setStyle(new Notification.BigTextStyle().bigText(reason)).setAutoCancel(true).build());
        } catch (RuntimeException denied) { /* Also shown in the app. */ }
    }

    private static final android.os.Handler main = new android.os.Handler(android.os.Looper.getMainLooper());
    private static android.speech.tts.TextToSpeech voice;
    static void askAloud(Context c,String token,boolean shown) {
        main.post(() -> {
            try {
                android.speech.tts.TextToSpeech[] holder = new android.speech.tts.TextToSpeech[1];
                java.util.concurrent.atomic.AtomicBoolean done = new java.util.concurrent.atomic.AtomicBoolean();
                java.util.function.Consumer<Boolean> finish = ok -> main.post(() -> {
                    if (!done.compareAndSet(false,true)) return;
                    if (voice == holder[0]) { voice.shutdown(); voice = null; }
                    if (!shown) HaleyContextWatch.spoken(token,ok);
                });
                voice = holder[0] = new android.speech.tts.TextToSpeech(c,status -> main.post(() -> {
                    if (voice != holder[0] || status != android.speech.tts.TextToSpeech.SUCCESS) {
                        finish.accept(false); return;
                    }
                    voice.setOnUtteranceProgressListener(new android.speech.tts.UtteranceProgressListener() {
                        public void onStart(String id) {}
                        public void onDone(String id) { finish.accept(true); }
                        public void onError(String id) { finish.accept(false); }
                    });
                    if (voice.speak("I detected a possible fall. Are you all right? Call my name and answer me, or tap the notice on your phone. After one minute without an answer I will text your fall contact.",
                            android.speech.tts.TextToSpeech.QUEUE_FLUSH,null,token) == android.speech.tts.TextToSpeech.ERROR)
                        finish.accept(false);
                }));
                main.postDelayed(() -> finish.accept(false),20_000);
            } catch (RuntimeException unavailable) { if (!shown) HaleyContextWatch.spoken(token,false); }
        });
    }

    static void fallSettled(Context c) {
        main.post(() -> { if (voice != null) { voice.shutdown(); voice = null; } });
        NotificationManager nm = c.getSystemService(NotificationManager.class);
        if (nm != null) nm.cancel("sensor:fall", 7312);
    }

    /** The message after the countdown, through the phone's own SMS app service. */
    static boolean sendText(Context c, String number, String text) {
        if (number == null || number.isBlank() || Build.VERSION.SDK_INT >= 23
                && c.checkSelfPermission(Manifest.permission.SEND_SMS) != PackageManager.PERMISSION_GRANTED) return false;
        try {
            // getSystemService gives an SmsManager only from Android 12; before that it is null and the
            // text was never sent (review Dec 30, #4). The same choice as HaleySms.
            @SuppressWarnings("deprecation")
            android.telephony.SmsManager sms = Build.VERSION.SDK_INT >= 31
                ? c.getSystemService(android.telephony.SmsManager.class) : android.telephony.SmsManager.getDefault();
            if (sms == null) return false;
            PendingIntent result = PendingIntent.getBroadcast(c,7315,
                new Intent(c,Answer.class).setAction("haley.fall.SENT"),
                PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_ONE_SHOT | PendingIntent.FLAG_CANCEL_CURRENT);
            sms.sendTextMessage(number, null, text, result, null);
            return true;
        } catch (RuntimeException refused) {
            return false;
        }
    }
}
