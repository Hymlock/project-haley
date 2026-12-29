package com.local.haley.agent.reader;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.content.Context;
import android.content.Intent;
import android.content.pm.ServiceInfo;
import android.media.MediaMetadata;
import android.media.session.MediaSession;
import android.media.session.PlaybackState;
import android.os.Build;
import android.os.IBinder;

/**
 * Keeps a book reading with the screen off: a media-playback foreground service with a media
 * notification (also on the lock screen) and a media session, so the notification buttons,
 * the lock screen and headset buttons all pause, resume, skip and go back.
 */
public final class HaleyReaderService extends Service {
    static final String CHANNEL = "haley_reader";
    static final int ID = 4711;
    static final String PLAY = "haley.reader.play", PAUSE = "haley.reader.pause", NEXT = "haley.reader.next",
            BACK = "haley.reader.back", STOP = "haley.reader.stop";

    private static volatile boolean running;
    private MediaSession session;

    /** Called by the reader whenever its state changes: starts, refreshes or ends the service. */
    static void update(Context c) {
        Context app = c.getApplicationContext();
        HaleyReader.State s = HaleyReader.get(app).state();
        boolean wanted = s == HaleyReader.State.PLAYING || s == HaleyReader.State.PAUSED || s == HaleyReader.State.LOADING;
        try {
            if (wanted) {
                Intent i = new Intent(app, HaleyReaderService.class);
                if (!running) app.startForegroundService(i);
                else app.startService(i);
            } else if (running) {
                app.stopService(new Intent(app, HaleyReaderService.class));
            }
        } catch (RuntimeException refused) {
            // Android refused a foreground start from the background: reading still works while
            // Haley is on screen; the notification comes when it next can.
            android.util.Log.i("flutter", "[HaleyReader] notification refused " + refused.getClass().getSimpleName());
        }
    }

    /** A message from the reader (the book ended, a file could not be read), as a plain notification. */
    static void note(Context c, String title, String text) {
        try {
            NotificationManager nm = c.getSystemService(NotificationManager.class);
            if (nm == null) return;
            nm.createNotificationChannel(new NotificationChannel(CHANNEL, "Haley reading aloud", NotificationManager.IMPORTANCE_LOW));
            nm.notify(ID + 1, new Notification.Builder(c, CHANNEL)
                    .setSmallIcon(com.privateagent.private_agent.R.drawable.ic_haley)
                    .setContentTitle(title == null ? "Haley" : title)
                    .setContentText(text)
                    .setVisibility(Notification.VISIBILITY_PRIVATE)
                    .setPublicVersion(new Notification.Builder(c, CHANNEL)
                            .setSmallIcon(com.privateagent.private_agent.R.drawable.ic_haley)
                            .setContentTitle("Haley reading aloud").build())
                    .setStyle(new Notification.BigTextStyle().bigText(text))
                    .setAutoCancel(true).build());
        } catch (RuntimeException ignored) { }
    }

    @Override public void onCreate() {
        super.onCreate();
        running = true;
        NotificationManager nm = getSystemService(NotificationManager.class);
        if (nm != null) {
            NotificationChannel ch = new NotificationChannel(CHANNEL, "Haley reading aloud", NotificationManager.IMPORTANCE_LOW);
            ch.setShowBadge(false);
            nm.createNotificationChannel(ch);
        }
        session = new MediaSession(this, "HaleyReader");
        session.setCallback(new MediaSession.Callback() {
            @Override public void onPlay() { HaleyReader.get(HaleyReaderService.this).resume(); }
            @Override public void onPause() { HaleyReader.get(HaleyReaderService.this).pause(); }
            @Override public void onStop() { HaleyReader.get(HaleyReaderService.this).stop(); }
            @Override public void onSkipToNext() { HaleyReader.get(HaleyReaderService.this).nextParagraph(); }
            @Override public void onSkipToPrevious() { HaleyReader.get(HaleyReaderService.this).previousParagraph(); }
            @Override public void onFastForward() { HaleyReader.get(HaleyReaderService.this).nextChapter(); }
            @Override public void onRewind() { HaleyReader.get(HaleyReaderService.this).previousChapter(); }
        });
        session.setActive(true);
    }

    @Override public int onStartCommand(Intent intent, int flags, int startId) {
        HaleyReader r = HaleyReader.get(this);
        String a = intent == null ? null : intent.getAction();
        if (a != null) {
            switch (a) {
                case PLAY: r.resume(); break;
                case PAUSE: r.pause(); break;
                case NEXT: r.nextParagraph(); break;
                case BACK: r.previousParagraph(); break;
                case STOP: r.stop(); break;
                default:
            }
        }
        Notification n = notification(r);
        if (Build.VERSION.SDK_INT >= 29) startForeground(ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK);
        else startForeground(ID, n);
        HaleyReader.State s = r.state();
        if (s == HaleyReader.State.IDLE || s == HaleyReader.State.FINISHED) stopSelf();
        return START_NOT_STICKY;
    }

    private PendingIntent action(String a, int code) {
        return PendingIntent.getService(this, code, new Intent(this, HaleyReaderService.class).setAction(a),
                PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT);
    }

    private Notification notification(HaleyReader r) {
        boolean playing = r.playing();
        String title = r.title() == null ? "Reading" : r.title();
        String text = r.state() == HaleyReader.State.LOADING ? "Opening..."
                : (playing ? "Reading, " : "Paused, ") + r.percent() + "% through";
        session.setMetadata(new MediaMetadata.Builder()
                // Media metadata is also surfaced outside this notification (e.g. lock screen and headset).
                .putString(MediaMetadata.METADATA_KEY_TITLE, "Haley reading aloud")
                .putString(MediaMetadata.METADATA_KEY_ARTIST, "Haley").build());
        session.setPlaybackState(new PlaybackState.Builder()
                .setActions(PlaybackState.ACTION_PLAY | PlaybackState.ACTION_PAUSE | PlaybackState.ACTION_PLAY_PAUSE
                        | PlaybackState.ACTION_SKIP_TO_NEXT | PlaybackState.ACTION_SKIP_TO_PREVIOUS
                        | PlaybackState.ACTION_FAST_FORWARD | PlaybackState.ACTION_REWIND | PlaybackState.ACTION_STOP)
                .setState(playing ? PlaybackState.STATE_PLAYING : PlaybackState.STATE_PAUSED,
                        PlaybackState.PLAYBACK_POSITION_UNKNOWN, r.speed()).build());
        Intent open = com.local.haley.agent.HaleyScreen.intent(this);
        Notification publicVersion = controls(new Notification.Builder(this, CHANNEL)
                .setContentTitle("Haley reading aloud"), playing).build();
        Notification.Builder b = controls(new Notification.Builder(this, CHANNEL)
                .setContentTitle(title)
                .setContentText(text)
                .setVisibility(Notification.VISIBILITY_PRIVATE)
                .setPublicVersion(publicVersion), playing);
        if (open != null) b.setContentIntent(PendingIntent.getActivity(this, 7, open, PendingIntent.FLAG_IMMUTABLE));
        return b.build();
    }

    private Notification.Builder controls(Notification.Builder builder, boolean playing) {
        return builder.setSmallIcon(com.privateagent.private_agent.R.drawable.ic_haley)
                .setOngoing(playing)
                .setDeleteIntent(action(STOP, 5))
                .addAction(new Notification.Action.Builder(null, "Back", action(BACK, 1)).build())
                .addAction(playing
                        ? new Notification.Action.Builder(null, "Pause", action(PAUSE, 2)).build()
                        : new Notification.Action.Builder(null, "Read", action(PLAY, 3)).build())
                .addAction(new Notification.Action.Builder(null, "Skip", action(NEXT, 4)).build())
                .addAction(new Notification.Action.Builder(null, "Stop", action(STOP, 6)).build())
                .setStyle(new Notification.MediaStyle().setMediaSession(session.getSessionToken()).setShowActionsInCompactView(0, 1, 2));
    }

    @Override public void onDestroy() {
        running = false;
        if (session != null) { session.setActive(false); session.release(); }
        super.onDestroy();
    }

    @Override public IBinder onBind(Intent intent) { return null; }
}
