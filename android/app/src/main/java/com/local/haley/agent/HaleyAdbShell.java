package com.local.haley.agent;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.RemoteInput;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.content.pm.PackageManager;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.provider.Settings;

import androidx.annotation.NonNull;

import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.InputStream;
import java.net.InetAddress;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.security.KeyFactory;
import java.security.KeyPair;
import java.security.KeyPairGenerator;
import java.security.PrivateKey;
import java.security.PublicKey;
import java.security.SecureRandom;
import java.security.cert.Certificate;
import java.security.cert.CertificateFactory;
import java.security.spec.PKCS8EncodedKeySpec;
import java.util.Date;
import java.util.HashMap;
import java.util.Map;
import java.util.Random;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.TimeUnit;

import android.sun.security.x509.AlgorithmId;
import android.sun.security.x509.CertificateAlgorithmId;
import android.sun.security.x509.CertificateExtensions;
import android.sun.security.x509.CertificateIssuerName;
import android.sun.security.x509.CertificateSerialNumber;
import android.sun.security.x509.CertificateSubjectName;
import android.sun.security.x509.CertificateValidity;
import android.sun.security.x509.CertificateVersion;
import android.sun.security.x509.CertificateX509Key;
import android.sun.security.x509.KeyIdentifier;
import android.sun.security.x509.SubjectKeyIdentifierExtension;
import android.sun.security.x509.X500Name;
import android.sun.security.x509.X509CertImpl;
import android.sun.security.x509.X509CertInfo;

import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodChannel;
import io.github.muntashirakon.adb.AbsAdbConnectionManager;
import io.github.muntashirakon.adb.AdbStream;
import io.github.muntashirakon.adb.android.AdbMdns;

/**
 * Haley's own shell: an ADB client inside the app that talks to this phone's own debugging
 * service over Wireless debugging. No PC and no companion app. The owner pairs once (the
 * pairing code from Developer options, typed into Haley's notification or said to her);
 * after that Haley connects by herself and runs commands with the shell's rights.
 *
 * Nothing here turns debugging on: Wireless debugging is the owner's to switch on, every
 * time (owner, Dec 6: no auto-restart). After a phone restart Haley can only say her shell is
 * off and open the page. The whole route stays off until the owner turns the shell route on.
 */
public final class HaleyAdbShell {
    private static final String CHANNEL = "haley/adb";
    private static final String PREFS = "haley_adb";
    private static final String NOTE_CHANNEL = "haley_adb_pairing";
    private static final int NOTE_ID = 4190;
    private static final String KEY_CODE = "code";
    private static final int MAX_OUTPUT = 512 * 1024;

    private static final ExecutorService WORK = Executors.newSingleThreadExecutor();
    // Answered while WORK is busy connecting: how things stand, and the pairing note.
    private static final ExecutorService QUICK = Executors.newSingleThreadExecutor();
    private static final HaleyShellState STATE = new HaleyShellState();
    private static final Object PAIRING = new Object();
    private static final Handler MAIN = new Handler(Looper.getMainLooper());
    private static volatile Manager manager;
    private static volatile AdbMdns pairingFinder;
    private static volatile int pairingPort = -1;
    private static volatile String lastError = "";

    private HaleyAdbShell() {}

    /** The connection, with Haley's own key (made once, kept in her private storage). */
    private static final class Manager extends AbsAdbConnectionManager {
        private final PrivateKey key;
        private final Certificate certificate;

        Manager(Context app) throws Exception {
            setApi(Build.VERSION.SDK_INT);
            setHostAddress("127.0.0.1");
            setTimeout(10, TimeUnit.SECONDS);
            File dir = new File(app.getFilesDir(), "adb");
            // The private key is kept sealed by Haley's Keystore key (security sweep S-10, Dec 9);
            // a plain key.pk8 from an older build is read once, sealed, and deleted.
            File keyFile = new File(dir, "key.pk8"), sealedFile = new File(dir, "key.sealed"), certFile = new File(dir, "cert.der");
            PrivateKey k = null;
            Certificate c = null;
            if ((sealedFile.isFile() || keyFile.isFile()) && certFile.isFile()) {
                try {
                    byte[] raw = sealedFile.isFile() ? openKey(sealedFile) : Files.readAllBytes(keyFile.toPath());
                    k = KeyFactory.getInstance("RSA").generatePrivate(new PKCS8EncodedKeySpec(raw));
                    if (!sealedFile.isFile()) {
                        sealKey(sealedFile, raw);
                        if (sealedFile.isFile()) keyFile.delete();
                    }
                    try (InputStream in = Files.newInputStream(certFile.toPath())) {
                        c = CertificateFactory.getInstance("X.509").generateCertificate(in);
                    }
                } catch (Exception unreadable) {
                    k = null;
                    c = null;
                }
            }
            if (k == null || c == null) {
                KeyPairGenerator gen = KeyPairGenerator.getInstance("RSA");
                gen.initialize(2048, new SecureRandom());
                KeyPair pair = gen.generateKeyPair();
                PublicKey pub = pair.getPublic();
                k = pair.getPrivate();
                String algorithm = "SHA512withRSA";
                Date from = new Date();
                Date to = new Date(from.getTime() + 20L * 365 * 86400000L);
                CertificateExtensions ext = new CertificateExtensions();
                ext.set("SubjectKeyIdentifier", new SubjectKeyIdentifierExtension(new KeyIdentifier(pub).getIdentifier()));
                X500Name name = new X500Name("CN=Haley");
                X509CertInfo info = new X509CertInfo();
                info.set("version", new CertificateVersion(2));
                info.set("serialNumber", new CertificateSerialNumber(new Random().nextInt() & Integer.MAX_VALUE));
                info.set("algorithmID", new CertificateAlgorithmId(AlgorithmId.get(algorithm)));
                info.set("subject", new CertificateSubjectName(name));
                info.set("key", new CertificateX509Key(pub));
                info.set("validity", new CertificateValidity(from, to));
                info.set("issuer", new CertificateIssuerName(name));
                info.set("extensions", ext);
                X509CertImpl made = new X509CertImpl(info);
                made.sign(k, algorithm);
                c = made;
                if (!dir.isDirectory() && !dir.mkdirs()) throw new java.io.IOException("no key folder");
                sealKey(sealedFile, k.getEncoded());
                keyFile.delete();
                Files.write(certFile.toPath(), c.getEncoded());
                // A new key is a new identity: the phone has to be paired with it.
                prefs(app).edit().putBoolean("paired", false).apply();
            }
            key = k;
            certificate = c;
        }

        private static final String KEY_NAME = "adb:key";

        private static byte[] openKey(File f) throws Exception {
            String plain = com.privateagent.private_agent.HaleySecrets.INSTANCE.open(KEY_NAME,
                    new String(Files.readAllBytes(f.toPath()), java.nio.charset.StandardCharsets.US_ASCII));
            if (plain == null) throw new java.io.IOException("sealed key unreadable");
            return android.util.Base64.decode(plain, android.util.Base64.NO_WRAP);
        }

        private static void sealKey(File f, byte[] raw) throws Exception {
            String sealed = com.privateagent.private_agent.HaleySecrets.INSTANCE.seal(KEY_NAME,
                    android.util.Base64.encodeToString(raw, android.util.Base64.NO_WRAP));
            Files.write(f.toPath(), sealed.getBytes(java.nio.charset.StandardCharsets.US_ASCII));
        }

        @NonNull @Override protected PrivateKey getPrivateKey() { return key; }
        @NonNull @Override protected Certificate getCertificate() { return certificate; }
        @NonNull @Override protected String getDeviceName() { return "Haley"; }
    }

    private static SharedPreferences prefs(Context c) {
        return c.getApplicationContext().getSharedPreferences(PREFS, Context.MODE_PRIVATE);
    }

    private static synchronized Manager manager(Context c) throws Exception {
        if (manager == null) manager = new Manager(c.getApplicationContext());
        return manager;
    }

    private static boolean wirelessOn(Context c) {
        return Settings.Global.getInt(c.getContentResolver(), "adb_wifi_enabled", 0) == 1;
    }

    static boolean secureGranted(Context c) {
        return c.checkSelfPermission("android.permission.WRITE_SECURE_SETTINGS") == android.content.pm.PackageManager.PERMISSION_GRANTED;
    }

    private static boolean onWifi(Context c) {
        android.net.ConnectivityManager cm = c.getSystemService(android.net.ConnectivityManager.class);
        if (cm == null) return false;
        android.net.NetworkCapabilities caps = cm.getNetworkCapabilities(cm.getActiveNetwork());
        return caps != null && caps.hasTransport(android.net.NetworkCapabilities.TRANSPORT_WIFI);
    }

    /** Developer options, scrolled to and highlighting the Wireless debugging row. */
    static Intent developerOptions() {
        android.os.Bundle args = new android.os.Bundle();
        args.putString(":settings:fragment_args_key", "toggle_adb_wireless");
        return new Intent(Settings.ACTION_APPLICATION_DEVELOPMENT_SETTINGS)
                .putExtra(":settings:fragment_args_key", "toggle_adb_wireless")
                .putExtra(":settings:show_fragment_args", args)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
    }

    /** Whether this phone has been paired with Haley's shell. Quick: safe on the screen's own thread. */
    static boolean paired(Context c) { return prefs(c).getBoolean("paired", false); }

    /** Where things stand, in facts read from the phone. */
    static Map<String, Object> status(Context c) {
        Map<String, Object> m = new HashMap<>();
        m.put("paired", prefs(c).getBoolean("paired", false));
        m.put("wireless", wirelessOn(c));
        m.put("wifi", onWifi(c));
        m.put("canRestart", false);
        // A look only: it makes no connection and no key, and never waits for one being made.
        final Manager now = manager;
        m.put("connected", STATE.connected(() -> now != null && now.isConnected()));
        m.put("connecting", STATE.connecting());
        m.put("offlinePort", offlinePort(c));
        m.put("kept", offlinePort(c) && probeOpen()); // ready for no Wi-Fi right now
        m.put("pairing", pairingFinder != null);
        m.put("pairingSeen", pairingPort > 0);
        m.put("error", lastError);
        return m;
    }

    /**
     * Connects to this phone's debugging service when the owner has Wireless debugging on.
     * It never switches it on. False with the reason in lastError when it cannot.
     */
    static boolean connect(Context c) { return connect(c, HaleyShellState.Why.NEEDED); }

    private static boolean connect(Context c, HaleyShellState.Why why) {
        return STATE.connect(() -> connectNow(c, why));
    }

    private static volatile int connectPort = -1;

    /** Ports open on the phone itself in the range Wireless debugging picks from, nearest first. */
    private static java.util.List<Integer> openLocalPorts() {
        java.util.List<Integer> open = java.util.Collections.synchronizedList(new java.util.ArrayList<>());
        java.util.concurrent.ExecutorService pool = Executors.newFixedThreadPool(32);
        try {
            java.util.List<java.util.concurrent.Callable<Void>> jobs = new java.util.ArrayList<>();
            // Android lets the kernel pick Wireless debugging's port from its ephemeral range
            // (32768 to 60999 by default; some vendors widen it), so the whole upper range is checked.
            for (int base = 30000; base < 65536; base += 250) {
                final int from = base;
                jobs.add(() -> {
                    for (int port = from; port < Math.min(from + 250, 65536); port++) {
                        if (Thread.currentThread().isInterrupted()) return null; // out of time: stop knocking
                        if (port == LOCAL_PORT) continue;
                        try (java.net.Socket s = new java.net.Socket()) {
                            s.connect(new java.net.InetSocketAddress("127.0.0.1", port), 60);
                            open.add(port);
                        } catch (java.io.IOException closed) {
                            // nothing listening
                        }
                    }
                    return null;
                });
            }
            pool.invokeAll(jobs, 15, TimeUnit.SECONDS);
        } catch (InterruptedException stop) {
            Thread.currentThread().interrupt();
        } finally {
            pool.shutdownNow();
        }
        java.util.List<Integer> out = new java.util.ArrayList<>(open);
        java.util.Collections.sort(out);
        HaleyDiagnostics.line("adb local ports open=" + out.size());
        return out.size() > 12 ? out.subList(0, 12) : out;
    }
    private static volatile long lastFailedAt = -100_000;
    private static AdbMdns connectFinder;

    /** Keeps listening for Wireless debugging's connect port once paired. */
    private static synchronized void watchConnectPort(Context app) {
        if (connectFinder != null) return;
        try {
            connectFinder = new AdbMdns(app, AdbMdns.SERVICE_TYPE_TLS_CONNECT, (InetAddress host, int port) -> {
                if (port > 0 && port != connectPort) {
                    connectPort = port;
                    lastFailedAt = -100_000;
                    HaleyDiagnostics.line("adb connect port seen");
                }
            });
            connectFinder.start();
        } catch (RuntimeException unavailable) {
            connectFinder = null;
        }
    }

    /**
     * Wireless debugging off and on again, on the owner's Reconnect tap. Android 12 stops its
     * network name service when nobody uses it, and the debugging service never announces itself
     * again after that (Motorola, Dec 12: every reconnect failed once an update had closed Haley).
     * Started afresh it announces a new port. True when the port was seen.
     */
    private static boolean announceAgain(Context app) {
        if (!onWifi(app) || !secureGranted(app)) return false;
        android.content.ContentResolver settings = app.getContentResolver();
        try {
            synchronized (HaleyAdbShell.class) {
                if (connectFinder != null) { try { connectFinder.stop(); } catch (RuntimeException gone) { } }
                connectFinder = null;
                connectPort = -1;
            }
            try {
                Settings.Global.putInt(settings, "adb_wifi_enabled", 0);
                Thread.sleep(1500);
            } finally {
                Settings.Global.putInt(settings, "adb_wifi_enabled", 1); // never left off
            }
            for (int i = 0; i < 20 && !wirelessOn(app); i++) Thread.sleep(250);
            Thread.sleep(500);
            watchConnectPort(app);
            for (int i = 0; i < 40 && connectPort <= 0; i++) Thread.sleep(250);
        } catch (InterruptedException stop) {
            Thread.currentThread().interrupt();
        } catch (RuntimeException refused) {
            HaleyDiagnostics.line("adb wireless restart refused " + refused.getClass().getSimpleName());
        }
        HaleyDiagnostics.line("adb wireless restarted, port seen=" + (connectPort > 0));
        return connectPort > 0;
    }

    private static boolean connectNow(Context c, HaleyShellState.Why why) {
        Context app = c.getApplicationContext();
        final boolean ownerAsked = why.owner();
        try {
            Manager m = manager(app);
            if (m.isConnected()) return true;
            if (!prefs(app).getBoolean("paired", false)) { lastError = "not_paired"; return false; }
            // Offline reconnect (owner, Dec 8): with the owner's switch on, port 5555 stays open
            // without Wi-Fi until the phone restarts.
            if (offlinePort(app) && prefs(app).getBoolean(KEY_LOCAL_PORT, false)) {
                if (connectLocalPort(m)) { lastError = ""; return true; }
                // Owner's phone, Dec 10: offline in airplane mode the port refused every try
                // from the long-running process, and connected at once from a fresh one. A
                // connection manager left over from the Wi-Fi session is dropped and the
                // port is tried once more with a new one.
                if (ownerAsked) {
                    try { m.close(); } catch (Exception ignored) { }
                    synchronized (HaleyAdbShell.class) { manager = null; }
                    m = manager(app);
                    if (connectLocalPort(m)) { lastError = ""; return true; }
                }
            }
            // Owner, Dec 30: after a phone restart she reconnects by herself "as long as I have already
            // turned it on to remain connected": only with the keep-connected switch on, never without it.
            if (!wirelessOn(app) && (ownerAsked || routeOn(app) && offlinePort(app)) && onWifi(app) && secureGranted(app)) {
                // Owner, Dec 8: with the secure-settings grant, the owner's tap switches Wireless
                // debugging on (Android allows it only on Wi-Fi), so a restart needs no trip to
                // Developer options.
                try {
                    Settings.Global.putInt(app.getContentResolver(), "adb_wifi_enabled", 1);
                    for (int i = 0; i < 20 && !wirelessOn(app); i++) Thread.sleep(250);
                    Thread.sleep(1500); // the service announces its port a moment after
                    HaleyDiagnostics.line("adb wireless switched on=" + wirelessOn(app));
                } catch (Exception refused) {
                    HaleyDiagnostics.line("adb wireless switch refused " + refused.getClass().getSimpleName());
                }
            }
            if (!wirelessOn(app)) {
                if (!onWifi(app)) { lastError = "no_wifi"; return false; }
                lastError = "wireless_off";
                return false;
            }
            boolean ok = false;
            // Owner's phone, Dec 8: connectTls's own search timed out every time after a good
            // pairing. A finder that keeps listening catches the port whenever it is announced,
            // and a recent failure is not retried for every command (that stalled setup).
            watchConnectPort(app);
            if (connectPort <= 0) connectPort = prefs(app).getInt("lastPort", -1); // until a restart moves it
            if (connectPort > 0) {
                try { ok = m.connect("127.0.0.1", connectPort); } catch (Exception stale) { connectPort = -1; }
            }
            if (!ok && why.mayRestartWireless() && announceAgain(app)) {
                try { ok = m.connect("127.0.0.1", connectPort); } catch (Exception stale) { connectPort = -1; }
            }
            if (ok) {
                lastError = "";
                // Kept, so a restart of Haley finds it without asking the network.
                prefs(app).edit().putInt("lastPort", connectPort).apply();
                HaleyDiagnostics.line("adb connect ok=true port");
                // Every connection keeps the shell for later without Wi-Fi when the owner's switch is on,
                // not only a tap: after a restart it was paired and used all evening on Wi-Fi, never kept,
                // and gone the next day at work (owner's RedMagic, Dec 13-14).
                openLocalPort(app, m);
                return true;
            }
            long now = android.os.SystemClock.elapsedRealtime();
            if (!ownerAsked && now - lastFailedAt < 20_000) return false;
            try {
                ok = m.connectTls(app, 5000);
            } catch (io.github.muntashirakon.adb.AdbPairingRequiredException unpaired) {
                prefs(app).edit().putBoolean("paired", false).apply();
                lastError = "not_paired";
                return false;
            } catch (InterruptedException notFound) {
                // Owner's phone, Dec 8: the network search never found the connect service.
                // Wireless debugging also listens on the phone itself: look for it there.
                HaleyDiagnostics.line("adb connect search timed out; trying local ports");
            }
            if (!ok) {
                for (int port : openLocalPorts()) {
                    try {
                        if (m.connect("127.0.0.1", port)) {
                            ok = true;
                            connectPort = port;
                            prefs(app).edit().putInt("lastPort", port).apply();
                            HaleyDiagnostics.line("adb connect ok=true local scan");
                            break;
                        }
                    } catch (Exception notAdb) {
                        // Another app's port, or adbd refused this key: try the next.
                        if (notAdb instanceof io.github.muntashirakon.adb.AdbPairingRequiredException) {
                            HaleyDiagnostics.line("adb local port wants pairing");
                        }
                    }
                }
            }
            if (!ok) lastFailedAt = android.os.SystemClock.elapsedRealtime();
            lastError = ok ? "" : "no_service";
            HaleyDiagnostics.line("adb connect ok=" + ok);
            if (ok) openLocalPort(app, m);
            return ok;
        } catch (Exception failed) {
            lastFailedAt = android.os.SystemClock.elapsedRealtime();
            lastError = "connect:" + failed.getClass().getSimpleName();
            HaleyDiagnostics.line("adb connect failed " + failed.getClass().getSimpleName());
            return false;
        }
    }

    /**
     * Ends an app without losing what it has scheduled. Android's hard stop wipes an app's alarms too:
     * "close the clock" would have silenced the owner's morning alarm (Dec 12), so Haley never uses it.
     * stop-app keeps them; an older Android without it ends only what is in the background (kill).
     * Whether it is gone is looked at after, never assumed. The same as HaleyShell.endApp.
     */
    static String endApp(String pkg) {
        return "am stop-app " + pkg + "; pidof " + pkg + " >/dev/null && am kill " + pkg;
    }

    /** Runs one command with the shell's rights and returns what it printed; null when there is no shell. */
    static String run(Context c, String command, long timeoutMs) {
        if (!connect(c)) return null;
        final long began = android.os.SystemClock.elapsedRealtime();
        // Only the command's first word goes in the log, never its arguments or its output.
        final String name = command.trim().split("\\s+", 2)[0];
        Future<String> job = Executors.newSingleThreadExecutor().submit(() -> {
            // 2>&1 inside the command keeps errors with the output; the service gives one stream.
            try (AdbStream stream = manager(c).openStream("shell:" + command)) {
                ByteArrayOutputStream out = new ByteArrayOutputStream();
                byte[] buf = new byte[8192];
                // Read from the stream itself until it says it has ended. Its InputStream
                // wrapper reports the end as soon as the far side closes, with output still
                // waiting, which cut long answers (the shortcut list) short.
                while (true) {
                    int n;
                    try {
                        n = stream.read(buf, 0, buf.length);
                    } catch (java.io.IOException ended) {
                        break; // closed and drained
                    }
                    if (n < 0) break;
                    if (n == 0) { Thread.sleep(5); continue; }
                    if (out.size() < MAX_OUTPUT) out.write(buf, 0, Math.min(n, MAX_OUTPUT - out.size()));
                }
                return new String(out.toByteArray(), StandardCharsets.UTF_8);
            }
        });
        try {
            String out = job.get(timeoutMs, TimeUnit.MILLISECONDS);
            HaleyDiagnostics.line("adb run " + name + " ms=" + (android.os.SystemClock.elapsedRealtime() - began)
                    + " chars=" + (out == null ? -1 : out.length()));
            return out;
        } catch (java.util.concurrent.TimeoutException slow) {
            job.cancel(true);
            lastError = "timeout";
            HaleyDiagnostics.line("adb run " + name + " timeout after " + timeoutMs + " ms");
            return null;
        } catch (Exception failed) {
            lastError = "run:" + failed.getClass().getSimpleName();
            HaleyDiagnostics.line("adb run " + name + " failed " + failed.getClass().getSimpleName());
            try { manager(c).disconnect(); } catch (Exception ignored) { }
            return null;
        }
    }

    // ---- pairing -------------------------------------------------------------------------

    /**
     * Starts looking for the pairing service the phone opens while "Pair device with pairing
     * code" is on its screen, and puts up a notification where the owner types the code
     * without leaving that screen.
     */
    static void pairStart(Context c) { synchronized (PAIRING) {
        Context app = c.getApplicationContext();
        pairingPort = -1;
        if (pairingFinder != null) pairingFinder.stop();
        pairingFinder = new AdbMdns(app, AdbMdns.SERVICE_TYPE_TLS_PAIRING, (InetAddress host, int port) -> {
            if (port > 0 && pairingPort != port) {
                pairingPort = port;
                // The pairing screen just opened: pop the note down now, with sound, so the owner
                // sees where the code goes without leaving Settings (owner, Dec 8).
                NotificationManager nm = app.getSystemService(NotificationManager.class);
                if (nm != null) nm.cancel(NOTE_ID);
                showPairingNote(app, "Tap \"Enter pairing code\" here and type the six digits shown on the screen.");
            }
        });
        pairingFinder.start();
        showPairingNote(app, "Open Developer options, Wireless debugging, Pair device with pairing code. Then type the code here.");
    } }

    static void pairStop(Context c) { synchronized (PAIRING) {
        if (pairingFinder != null) pairingFinder.stop();
        pairingFinder = null;
        NotificationManager nm = c.getSystemService(NotificationManager.class);
        if (nm != null) nm.cancel(NOTE_ID);
    } }

    /** Pairs with the code on the phone's screen. Returns "" when paired, else the reason. */
    static String pair(Context c, String code) {
        Context app = c.getApplicationContext();
        String digits = code == null ? "" : code.replaceAll("[^0-9]", "");
        if (digits.length() != 6) return "bad_code";
        try {
            if (pairingFinder == null) pairStart(app);
            for (int i = 0; i < 40 && pairingPort <= 0; i++) Thread.sleep(250);
            if (pairingPort <= 0) return "no_pairing_screen";
            boolean ok = manager(app).pair(pairingPort, digits);
            HaleyDiagnostics.line("adb pair ok=" + ok);
            if (!ok) return "refused";
            prefs(app).edit().putBoolean("paired", true).apply();
            pairStop(app);
            Thread.sleep(800);
            connect(app);
            return "";
        } catch (Exception failed) {
            HaleyDiagnostics.line("adb pair failed " + failed.getClass().getSimpleName());
            return "failed:" + failed.getClass().getSimpleName();
        }
    }

    private static void showPairingNote(Context app, String text) {
        try {
            NotificationManager nm = app.getSystemService(NotificationManager.class);
            if (nm == null) return;
            if (nm.getNotificationChannel(NOTE_CHANNEL) == null) {
                nm.createNotificationChannel(new NotificationChannel(NOTE_CHANNEL, "Haley pairing", NotificationManager.IMPORTANCE_HIGH));
            }
            if (nm.getNotificationChannel(NOTE_CHANNEL) != null && nm.getNotificationChannel(NOTE_CHANNEL).getImportance() < NotificationManager.IMPORTANCE_HIGH) {
                HaleyDiagnostics.line("adb pairing note channel lowered by owner");
            }
            Intent reply = new Intent(app, PairingReply.class);
            PendingIntent send = PendingIntent.getBroadcast(app, 0, reply,
                    PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_MUTABLE);
            Notification.Action enter = new Notification.Action.Builder(null, "Enter pairing code", send)
                    .addRemoteInput(new RemoteInput.Builder(KEY_CODE).setLabel("Six-digit pairing code").build())
                    .build();
            nm.notify(NOTE_ID, new Notification.Builder(app, NOTE_CHANNEL)
                    .setSmallIcon(com.privateagent.private_agent.R.drawable.ic_haley)
                    .setContentTitle("Pair Haley with this phone")
                    .setContentText(text)
                    .setStyle(new Notification.BigTextStyle().bigText(text))
                    .setOngoing(true)
                    .setCategory(Notification.CATEGORY_REMINDER)
                    .addAction(enter)
                    .build());
        } catch (RuntimeException notAllowed) {
            // No notification permission: the code can still be typed or said in Haley.
        }
    }

    /** The owner's code, typed into the notification. */
    public static final class PairingReply extends BroadcastReceiver {
        @Override public void onReceive(Context context, Intent intent) {
            Bundle typed = RemoteInput.getResultsFromIntent(intent);
            CharSequence code = typed == null ? null : typed.getCharSequence(KEY_CODE);
            if (code == null) return;
            final Context app = context.getApplicationContext();
            final PendingResult pending = goAsync();
            WORK.execute(() -> {
                String out = pair(app, code.toString());
                if (!out.isEmpty()) {
                    showPairingNote(app, switch (out) {
                        case "bad_code" -> "That was not a six-digit code. Type the code shown on the pairing screen.";
                        case "no_pairing_screen" -> "I cannot see the pairing screen. Keep \"Pair device with pairing code\" open and type the code again.";
                        default -> "The phone did not accept that code. Type the code shown now.";
                    });
                } else {
                    NotificationManager nm = app.getSystemService(NotificationManager.class);
                    if (nm != null) {
                        nm.notify(NOTE_ID, new Notification.Builder(app, NOTE_CHANNEL)
                                .setSmallIcon(com.privateagent.private_agent.R.drawable.ic_haley)
                                .setContentTitle("Haley is paired")
                                .setContentText("Her own shell is ready. You can close Developer options.")
                                .setTimeoutAfter(8000)
                                .build());
                    }
                }
                pending.finish();
            });
        }
    }

    /**
     * After a phone restart, or when Android closed Haley: with the shell route and the
     * keep-connected switch both on, and Haley paired, she connects again by herself. With either
     * switch off nothing happens.
     */
    public static void comeBack(Context c) {
        final Context app = c.getApplicationContext();
        if (!routeOn(app) || !offlinePort(app) || !prefs(app).getBoolean("paired", false)) return;
        WORK.execute(() -> {
            boolean ok = connect(app);
            HaleyDiagnostics.init(app);
            HaleyDiagnostics.line("shell came back by itself=" + ok + (ok ? "" : " (" + lastError + ")"));
        });
    }

    // ---- "the skill shell is off" ----------------------------------------------------------

    private static final int OFF_NOTE_ID = 4191;

    static boolean routeOn(Context app) {
        return app.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
                .getBoolean("flutter.haley_skill_shell", true); // on by default, as in Dart (HaleyShell.on, 7dacfae0)
    }

    /**
     * After a restart Android switches Wireless debugging off, so the shell is down. Called
     * only when something the owner asked for really needs the shell and no other way did it
     * (never at start-up): Haley says so in a notification with a Restart button, and
     * changes nothing until it is tapped.
     */
    static void checkAndTell(Context c) {
        final Context app = c.getApplicationContext();
        if (!routeOn(app) || !prefs(app).getBoolean("paired", false)) return;
        NotificationManager nm = app.getSystemService(NotificationManager.class);
        if (connect(app)) { if (nm != null) nm.cancel(OFF_NOTE_ID); return; }
        if (nm == null) return;
        try {
            if (nm.getNotificationChannel(NOTE_CHANNEL) == null) {
                nm.createNotificationChannel(new NotificationChannel(NOTE_CHANNEL, "Haley pairing", NotificationManager.IMPORTANCE_HIGH));
            }
            if (nm.getNotificationChannel(NOTE_CHANNEL) != null && nm.getNotificationChannel(NOTE_CHANNEL).getImportance() < NotificationManager.IMPORTANCE_HIGH) {
                HaleyDiagnostics.line("adb pairing note channel lowered by owner");
            }
            PendingIntent tap = PendingIntent.getBroadcast(app, 1, new Intent(app, Restart.class),
                    PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE);
            String why = !onWifi(app)
                    ? "Android only allows it on Wi-Fi. Skills use their other ways until then."
                    : "Android turned Wireless debugging off at the restart. Tap Restart to bring it back.";
            nm.notify(OFF_NOTE_ID, new Notification.Builder(app, NOTE_CHANNEL)
                    .setSmallIcon(com.privateagent.private_agent.R.drawable.ic_haley)
                    .setContentTitle("Haley's shell isn't connected")
                    .setContentText(why)
                    .setStyle(new Notification.BigTextStyle().bigText(why))
                    .setOnlyAlertOnce(true)
                    .addAction(new Notification.Action.Builder(null, "Restart", tap).build())
                    .build());
        } catch (RuntimeException notAllowed) {
            // No notification permission: the Skills page shows the same state.
        }
    }

    /** The owner tapped Restart: bring the shell back, in the open. */
    public static final class Restart extends BroadcastReceiver {
        @Override public void onReceive(Context context, Intent intent) {
            final Context app = context.getApplicationContext();
            final PendingResult pending = goAsync();
            WORK.execute(() -> {
                boolean ok = connect(app, HaleyShellState.Why.RECONNECT);
                NotificationManager nm = app.getSystemService(NotificationManager.class);
                if (ok) {
                    if (nm != null) nm.cancel(OFF_NOTE_ID);
                } else {
                    // Haley may not switch it on herself here: open the page where the owner
                    // does, and reconnect as soon as it is on.
                    try {
                        app.startActivity(developerOptions());
                    } catch (RuntimeException none) { /* the notification stays */ }
                    for (int i = 0; i < 40 && !ok; i++) {
                        try { Thread.sleep(3000); } catch (InterruptedException stop) { break; }
                        if (wirelessOn(app)) ok = connect(app);
                    }
                    if (ok && nm != null) nm.cancel(OFF_NOTE_ID);
                }
                pending.finish();
            });
        }
    }


    private static final String KEY_LOCAL_PORT = "local5555";
    private static final String KEY_OFFLINE = "offlinePort";
    private static final int LOCAL_PORT = 5555;

    /**
     * The owner's switch: keep the shell without Wi-Fi, through port 5555. Off until it is turned
     * on; a phone that already worked this way keeps it. Turned off, nothing opens the port again.
     */
    private static boolean offlinePort(Context c) {
        return prefs(c).getBoolean(KEY_OFFLINE, prefs(c).getBoolean(KEY_LOCAL_PORT, false));
    }

    /** The owner flipped that switch. Returns whether the port is now as asked. */
    private static boolean setOfflinePort(Context app, boolean on) {
        prefs(app).edit().putBoolean(KEY_OFFLINE, on).apply();
        if (on) return connect(app, HaleyShellState.Why.ASKED) && probeOpen();
        if (probeOpen() && connect(app)) {
            try {
                Manager m = manager(app);
                // The debugging service starts again without the port; Wireless debugging stays as it is.
                try (AdbStream s = m.openStream("usb:")) { /* restarting */ } catch (Exception restarting) { }
                for (int i = 0; i < 20 && probeOpen(); i++) Thread.sleep(250);
                try { m.disconnect(); } catch (Exception ignored) { }
            } catch (Exception failed) {
                HaleyDiagnostics.line("adb local port close failed " + failed.getClass().getSimpleName());
            }
        }
        boolean closed = !probeOpen();
        if (closed) prefs(app).edit().putBoolean(KEY_LOCAL_PORT, false).apply();
        HaleyDiagnostics.line("adb local port closed=" + closed);
        return closed;
    }

    /** A plain connection to 127.0.0.1:5555 with Haley's paired key; false when the port is closed. */
    private static boolean connectLocalPort(Manager m) {
        try (java.net.Socket probe = new java.net.Socket()) {
            probe.connect(new java.net.InetSocketAddress("127.0.0.1", LOCAL_PORT), 700);
        } catch (Exception closed) {
            return false;
        }
        try {
            boolean ok = m.connect(LOCAL_PORT);
            HaleyDiagnostics.line("adb local port ok=" + ok);
            return ok;
        } catch (Exception failed) {
            String why = String.valueOf(failed.getMessage()).replaceAll("[^A-Za-z0-9 .:_-]", "");
            HaleyDiagnostics.line("adb local port failed " + failed.getClass().getSimpleName() + " " + (why.length() > 80 ? why.substring(0, 80) : why));
            return false;
        }
    }

    /**
     * Only with the owner's switch on: asks this phone's debugging service to also listen on
     * port 5555 ("adb tcpip 5555"). That port then works with Wi-Fi off and Wireless debugging
     * off, until the phone restarts. It changes no setting. The service answers on every network
     * the phone is on, not only on the phone itself; a computer still needs a key the owner allowed.
     */
    private static void openLocalPort(Context app, Manager m) {
        if (!offlinePort(app)) return;
        if (prefs(app).getBoolean(KEY_LOCAL_PORT, false) && probeOpen()) return;
        try {
            try (AdbStream s = m.openStream("tcpip:" + LOCAL_PORT)) { /* adbd restarts on 5555 */ }
        } catch (Exception ignored) {
            // adbd restarting closes the stream: expected.
        }
        for (int i = 0; i < 20 && !probeOpen(); i++) {
            try { Thread.sleep(250); } catch (InterruptedException stop) { Thread.currentThread().interrupt(); return; }
        }
        boolean open = probeOpen();
        prefs(app).edit().putBoolean(KEY_LOCAL_PORT, open).apply();
        HaleyDiagnostics.line("adb local port opened=" + open);
        if (open) {
            try { m.disconnect(); } catch (Exception ignored) { }
            connectLocalPort(m);
        }
    }

    private static boolean probeOpen() {
        try (java.net.Socket probe = new java.net.Socket()) {
            probe.connect(new java.net.InetSocketAddress("127.0.0.1", LOCAL_PORT), 500);
            return true;
        } catch (Exception closed) {
            return false;
        }
    }

    /**
     * One tap from the Shizuku setup row: connects Haley's own shell (the local port first,
     * then Wireless debugging) and runs Shizuku's own starter. Returns what to tell the owner.
     */
    static String startShizuku(Context c) {
        Context app = c.getApplicationContext();
        if (!connect(app, HaleyShellState.Why.ASKED)) {
            return switch (lastError) {
                case "not_paired" -> "Pair Haley's shell once first: Skills, Shell, Pair.";
                case "no_wifi" -> "After a phone restart Shizuku needs Wi-Fi (or a USB cable) once. Connect to any Wi-Fi, turn on Wireless debugging, then tap again.";
                case "wireless_off" -> secureGranted(app)
                        ? "Wireless debugging did not come on. Turn it on in Developer options, then tap again."
                        : "Turn on Wireless debugging in Developer options once after a restart, then tap again. After that it works offline until the next restart. Grant Secure settings once over USB and Haley does this step herself.";
                default -> "Haley's shell could not connect (" + lastError + ").";
            };
        }
        String out = run(app, "p=$(pm path moe.shizuku.privileged.api 2>/dev/null | head -n 1 | sed 's/^package://; s#/base.apk$##'); "
                + "if [ -z \"$p\" ]; then echo NOT_INSTALLED; "
                + "elif [ -x \"$p/lib/arm64/libshizuku.so\" ]; then \"$p/lib/arm64/libshizuku.so\" 2>&1; "
                + "elif [ -x \"$p/lib/arm/libshizuku.so\" ]; then \"$p/lib/arm/libshizuku.so\" 2>&1; "
                + "else sh /storage/emulated/0/Android/data/moe.shizuku.privileged.api/start.sh 2>&1; fi", 30000L);
        HaleyDiagnostics.line("shizuku start chars=" + (out == null ? -1 : out.length()));
        if (out == null) return "Haley's shell stopped before Shizuku started.";
        if (out.contains("NOT_INSTALLED")) return "Shizuku is not installed.";
        return "Started Shizuku.";
    }

    // ---- channel -------------------------------------------------------------------------

    public static void register(Context context, BinaryMessenger messenger) {
        final Context app = context.getApplicationContext();
        new MethodChannel(messenger, CHANNEL).setMethodCallHandler((call, result) -> {
            switch (call.method) {
                case "status" -> QUICK.execute(() -> { Map<String, Object> s = status(app); MAIN.post(() -> result.success(s)); });
                case "tellOff" -> WORK.execute(() -> { checkAndTell(app); MAIN.post(() -> result.success(null)); });
                case "pairStart" -> QUICK.execute(() -> {
                    try { pairStart(app); } catch (RuntimeException unavailable) {
                        HaleyDiagnostics.line("adb pairing search unavailable " + unavailable.getClass().getSimpleName());
                    }
                    MAIN.post(() -> result.success(null));
                });
                case "pairStop" -> QUICK.execute(() -> { pairStop(app); MAIN.post(() -> result.success(null)); });
                case "offlinePortOn" -> QUICK.execute(() -> { boolean on = offlinePort(app); MAIN.post(() -> result.success(on)); });
                case "offlinePort" -> {
                    final boolean on = Boolean.TRUE.equals(call.arguments);
                    WORK.execute(() -> { boolean ok = setOfflinePort(app, on); MAIN.post(() -> result.success(ok)); });
                }
                case "pair" -> {
                    final String code = call.arguments instanceof String s ? s : "";
                    WORK.execute(() -> { String out = pair(app, code); MAIN.post(() -> result.success(out)); });
                }
                case "connect" -> WORK.execute(() -> { boolean ok = connect(app); MAIN.post(() -> result.success(ok)); });
                // The Restart button on the Skills page: the owner's own tap.
                case "restart" -> WORK.execute(() -> { boolean ok = connect(app, HaleyShellState.Why.RECONNECT); MAIN.post(() -> result.success(ok)); });
                case "startShizuku" -> WORK.execute(() -> { String out = startShizuku(app); MAIN.post(() -> result.success(out)); });
                case "run" -> {
                    final String command = call.argument("command");
                    final Number wait = call.argument("timeoutMs");
                    if (command == null || command.isEmpty()) { result.success(null); return; }
                    WORK.execute(() -> {
                        String out = run(app, command, wait == null ? 20000L : wait.longValue());
                        MAIN.post(() -> result.success(out));
                    });
                }
                case "openDeveloperOptions" -> {
                    try {
                        app.startActivity(developerOptions());
                        result.success(true);
                    } catch (RuntimeException none) {
                        result.success(false);
                    }
                }
                default -> result.notImplemented();
            }
        });
    }
}
