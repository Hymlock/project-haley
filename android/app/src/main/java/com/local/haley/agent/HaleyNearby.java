package com.local.haley.agent;

import android.Manifest;
import android.app.Activity;
import android.app.KeyguardManager;
import android.bluetooth.BluetoothAdapter;
import android.bluetooth.BluetoothClass;
import android.bluetooth.BluetoothDevice;
import android.bluetooth.BluetoothManager;
import android.content.Context;
import android.content.Intent;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.graphics.Matrix;
import android.graphics.Paint;
import android.graphics.RectF;
import android.graphics.pdf.PdfDocument;
import android.hardware.usb.UsbDevice;
import android.hardware.usb.UsbManager;
import android.media.AudioDeviceInfo;
import android.media.AudioManager;
import android.media.ExifInterface;
import android.net.nsd.NsdManager;
import android.net.nsd.NsdServiceInfo;
import android.os.Build;
import android.os.Bundle;
import android.os.CancellationSignal;
import android.os.Handler;
import android.os.Looper;
import android.os.ParcelFileDescriptor;
import android.os.SystemClock;
import android.os.storage.StorageManager;
import android.os.storage.StorageVolume;
import android.print.PageRange;
import android.print.PrintAttributes;
import android.print.PrintDocumentAdapter;
import android.print.PrintDocumentInfo;
import android.print.PrintManager;
import android.print.pdf.PrintedPdfDocument;
import android.provider.Settings;

import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.Inet4Address;
import java.net.InetAddress;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.Semaphore;
import java.util.concurrent.TimeUnit;
import java.util.function.BooleanSupplier;
import java.util.function.Consumer;

import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodChannel;

/**
 * What only Android can tell about devices around the phone (haley/nearby, see haley_nearby.dart):
 * services announced on the home network, paired Bluetooth devices, what is plugged in by USB, and
 * Android's own print window. Needs no window of its own, so the wake card has it too. Bluetooth
 * addresses never leave this class: each is the same salted hash the sensor record uses.
 */
public final class HaleyNearby {
    private HaleyNearby() { }

    private static final Handler main = new Handler(Looper.getMainLooper());
    private static final ExecutorService work = Executors.newCachedThreadPool();

    public static void register(Context context, BinaryMessenger messenger) {
        Context app = context.getApplicationContext();
        new MethodChannel(messenger, "haley/nearby").setMethodCallHandler((call, result) -> {
            switch (call.method) {
                case "services" -> {
                    List<String> types = call.argument("types");
                    Integer ms = call.argument("ms");
                    off(result, () -> services(app, types == null ? List.of() : types, ms == null ? 4000 : Math.min(ms, 15_000)));
                }
                case "attached" -> off(result, () -> attached(app));
                case "near" -> off(result, () -> near(app));
                case "open" -> result.success(open(app, call.argument("page")));
                case "print" -> print(app, call.argument("path"), call.argument("title"), Boolean.TRUE.equals(call.argument("temporary")), result::success);
                default -> result.notImplemented();
            }
        });
    }

    private interface Job { Object run() throws Exception; }

    private static void off(MethodChannel.Result result, Job job) {
        work.execute(() -> {
            Object out;
            try { out = job.run(); } catch (Exception failed) { out = null; }
            final Object told = out;
            main.post(() -> result.success(told));
        });
    }

    // ---- the home network ----------------------------------------------------------------------

    /** Android 17 asks the owner before an app may reach the home network; before that it is open. */
    private static boolean mayReachHome(Context c) {
        String p = "android.permission.ACCESS_LOCAL_NETWORK";
        try { c.getPackageManager().getPermissionInfo(p, 0); } catch (Exception older) { return true; }
        return HaleySensorStreams.granted(c, p);
    }

    /** Every announced service of these types, asked for its address one at a time as older Androids require. */
    private static List<Map<String, Object>> services(Context c, List<String> types, long ms) throws InterruptedException {
        List<Map<String, Object>> out = new ArrayList<>();
        NsdManager nsd = c.getSystemService(NsdManager.class);
        if (nsd == null || !mayReachHome(c)) return out;
        long until = SystemClock.elapsedRealtime() + ms;
        LinkedBlockingQueue<NsdServiceInfo> found = new LinkedBlockingQueue<>();
        List<NsdManager.DiscoveryListener> running = new ArrayList<>();
        for (String type : types) {
            NsdManager.DiscoveryListener l = new NsdManager.DiscoveryListener() {
                @Override public void onStartDiscoveryFailed(String t, int error) { }
                @Override public void onStopDiscoveryFailed(String t, int error) { }
                @Override public void onDiscoveryStarted(String t) { }
                @Override public void onDiscoveryStopped(String t) { }
                @Override public void onServiceFound(NsdServiceInfo s) { found.add(s); }
                @Override public void onServiceLost(NsdServiceInfo s) { }
            };
            try {
                nsd.discoverServices(type, NsdManager.PROTOCOL_DNS_SD, l);
                running.add(l);
            } catch (RuntimeException refused) { /* this kind is not looked for */ }
        }
        try {
            Set<String> asked = new HashSet<>();
            for (long left; (left = until - SystemClock.elapsedRealtime()) > 0; ) {
                NsdServiceInfo s = found.poll(left, TimeUnit.MILLISECONDS);
                if (s == null) break;
                if (!asked.add(s.getServiceType() + "|" + s.getServiceName())) continue;
                Map<String, Object> one = resolve(nsd, s, Math.min(1500, Math.max(200, until - SystemClock.elapsedRealtime())));
                if (one != null) out.add(one);
            }
        } finally {
            for (NsdManager.DiscoveryListener l : running)
                try { nsd.stopServiceDiscovery(l); } catch (RuntimeException over) { /* already stopped */ }
        }
        return out;
    }

    @SuppressWarnings("deprecation")
    private static Map<String, Object> resolve(NsdManager nsd, NsdServiceInfo s, long ms) throws InterruptedException {
        final Semaphore done = new Semaphore(0);
        final NsdServiceInfo[] got = {null};
        try {
            nsd.resolveService(s, new NsdManager.ResolveListener() {
                @Override public void onResolveFailed(NsdServiceInfo i, int error) { done.release(); }
                @Override public void onServiceResolved(NsdServiceInfo i) { got[0] = i; done.release(); }
            });
        } catch (RuntimeException refused) { return null; }
        if (!done.tryAcquire(ms, TimeUnit.MILLISECONDS) || got[0] == null) return null;
        NsdServiceInfo i = got[0];
        String host = null;
        List<InetAddress> all = Build.VERSION.SDK_INT >= 34 ? i.getHostAddresses() : i.getHost() == null ? List.of() : List.of(i.getHost());
        for (InetAddress a : all) if (a instanceof Inet4Address) { host = a.getHostAddress(); break; }
        if (host == null) return null;
        Map<String, String> txt = new HashMap<>();
        for (Map.Entry<String, byte[]> e : i.getAttributes().entrySet())
            txt.put(e.getKey(), e.getValue() == null ? "" : new String(e.getValue(), StandardCharsets.UTF_8));
        Map<String, Object> m = new HashMap<>();
        m.put("type", s.getServiceType());
        m.put("name", s.getServiceName());
        m.put("host", host);
        m.put("port", i.getPort());
        m.put("txt", txt);
        return m;
    }

    // ---- paired and plugged in -----------------------------------------------------------------

    private static boolean mayUseBluetooth(Context c) {
        return Build.VERSION.SDK_INT < 31 || HaleySensorStreams.granted(c, Manifest.permission.BLUETOOTH_CONNECT);
    }

    private static Set<BluetoothDevice> paired(Context c) {
        BluetoothManager bm = c.getSystemService(BluetoothManager.class);
        BluetoothAdapter adapter = bm == null ? null : bm.getAdapter();
        if (adapter == null || !mayUseBluetooth(c)) return Set.of();
        try {
            Set<BluetoothDevice> all = adapter.getBondedDevices();
            return all == null ? Set.of() : all;
        } catch (SecurityException refused) { return Set.of(); }
    }

    private static List<Map<String, Object>> attached(Context c) {
        List<Map<String, Object>> out = new ArrayList<>();
        Set<String> sounding = new HashSet<>();
        AudioManager audio = c.getSystemService(AudioManager.class);
        if (audio != null && Build.VERSION.SDK_INT >= 28)
            for (AudioDeviceInfo d : audio.getDevices(AudioManager.GET_DEVICES_OUTPUTS)) sounding.add(d.getAddress());
        for (BluetoothDevice d : paired(c)) {
            try {
                String name = Build.VERSION.SDK_INT >= 30 && d.getAlias() != null ? d.getAlias() : d.getName();
                if (name == null) continue;
                BluetoothClass made = d.getBluetoothClass();
                Map<String, Object> m = new HashMap<>();
                m.put("kind", "bluetooth");
                m.put("id", HaleySensorStreams.hash(c, d.getAddress()));
                m.put("name", name);
                m.put("class", made == null ? 0 : made.getDeviceClass());
                m.put("connected", sounding.contains(d.getAddress()) || connected(d));
                out.add(m);
            } catch (SecurityException refused) { break; }
        }
        UsbManager usb = c.getSystemService(UsbManager.class);
        if (usb != null) for (UsbDevice d : usb.getDeviceList().values()) {
            String name = d.getProductName() == null ? "USB device" : d.getProductName().trim();
            Map<String, Object> m = new HashMap<>();
            m.put("kind", "usb");
            m.put("id", String.format(Locale.ROOT, "%04x:%04x", d.getVendorId(), d.getProductId()));
            m.put("name", name);
            m.put("maker", d.getManufacturerName() == null ? "" : d.getManufacturerName().trim());
            out.add(m);
        }
        StorageManager storage = c.getSystemService(StorageManager.class);
        if (storage != null) for (StorageVolume v : storage.getStorageVolumes()) {
            if (!v.isRemovable() || v.getUuid() == null || !android.os.Environment.MEDIA_MOUNTED.equals(v.getState())) continue;
            Map<String, Object> m = new HashMap<>();
            m.put("kind", "usb");
            m.put("drive", true);
            m.put("id", v.getUuid());
            m.put("name", v.getDescription(c));
            m.put("path", v.getUuid());
            out.add(m);
        }
        return out;
    }

    /** Connected for anything, not only sound. Android has this for system apps; where it is closed to us it is not known. */
    private static boolean connected(BluetoothDevice d) {
        try { return Boolean.TRUE.equals(BluetoothDevice.class.getMethod("isConnected").invoke(d)); }
        catch (Exception closed) { return false; }
    }

    /** How strongly paired devices that announce themselves are heard now, by the same id as in attached; null when not allowed. */
    private static Map<String, Integer> near(Context c) {
        Map<String, String> ids = new HashMap<>(), names = new HashMap<>();
        for (BluetoothDevice d : paired(c)) {
            try {
                String id = HaleySensorStreams.hash(c, d.getAddress());
                ids.put(d.getAddress(), id);
                if (d.getName() != null) names.put(d.getName(), id);
            } catch (SecurityException refused) { return null; }
        }
        Map<String, Integer> best = new HashMap<>();
        boolean heard = HaleySensorStreams.leScan(c, 5000, r -> {
            String id = ids.get(r.getDevice().getAddress());
            // Earbuds announce themselves under a changing address, with their name.
            String name = r.getScanRecord() == null ? null : r.getScanRecord().getDeviceName();
            if (id == null && name != null) id = names.get(name);
            if (id == null) return;
            synchronized (best) { best.merge(id, r.getRssi(), Math::max); }
        });
        synchronized (best) { return heard ? new HashMap<>(best) : null; }
    }

    // ---- Android's own pages -------------------------------------------------------------------

    private static boolean open(Context c, String page) {
        if (page != null && page.startsWith("drive:")) {
            String id = page.substring("drive:".length());
            if (!id.matches("[0-9A-Za-z-]{1,64}")) return false;
            try {
                c.startActivity(new Intent(Intent.ACTION_VIEW).setDataAndType(
                        android.provider.DocumentsContract.buildDocumentUri("com.android.externalstorage.documents", id + ":"),
                        android.provider.DocumentsContract.Document.MIME_TYPE_DIR).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
                return true;
            } catch (RuntimeException none) { return false; }
        }
        String action = switch (String.valueOf(page)) {
            case "bluetooth" -> Settings.ACTION_BLUETOOTH_SETTINGS;
            case "cast" -> Settings.ACTION_CAST_SETTINGS;
            case "wifi" -> Settings.ACTION_WIFI_SETTINGS;
            default -> null;
        };
        if (action == null) return false;
        try { c.startActivity(new Intent(action).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)); return true; }
        catch (RuntimeException none) { return false; }
    }

    // ---- printing ------------------------------------------------------------------------------

    // Main-thread only. The intent carries an attempt ID, not a private path.
    private static PrintRequest waiting;
    private static long attempt;

    private record PrintRequest(File file, String title, boolean picture, boolean temporary,
                                Consumer<String> reply) {
        void discard() { if (temporary) file.delete(); }
    }

    private static boolean printLocked(Context c) {
        KeyguardManager k = c.getSystemService(KeyguardManager.class);
        return k == null || k.isDeviceLocked() || k.isKeyguardLocked();
    }

    /** Hands off only the verified native capture's independent temporary copy. */
    public static void printCapture(Context c, File copy, String title, BooleanSupplier current,
                                    Consumer<String> done) {
        print(c, copy.getPath(), title, true, current, status -> {
            if (!"OK".equals(status)) copy.delete();
            done.accept(status);
        });
    }

    /** Android previews one file. Only the owner may choose a printer and submit. */
    private static void print(Context c, String path, String title, boolean temporary, Consumer<String> done) {
        print(c, path, title, temporary, () -> true, done);
    }

    private static void print(Context c, String path, String title, boolean temporary,
                              BooleanSupplier current, Consumer<String> done) {
        if (printLocked(c)) { done.accept("LOCKED"); return; }
        if (!current.getAsBoolean()) { done.accept("CANCELLED"); return; }
        File f = path == null ? null : new File(path);
        if (f == null || !f.isFile() || !f.canRead()) { done.accept("GONE"); return; }
        work.execute(() -> {
            File pages;
            boolean picture = false;
            try {
                if (starts(f, "%PDF")) pages = f;
                else if (picture = isPicture(f)) pages = f;
                else pages = textPages(c, f);
            } catch (IOException | RuntimeException unreadable) { pages = null; }
            final File ready = pages;
            final boolean image = picture;
            main.post(() -> {
                final boolean converted = ready != null && !ready.equals(f);
                final String refused = printLocked(c) ? "LOCKED" :
                        !current.getAsBoolean() ? "CANCELLED" : ready == null ? "KIND" : null;
                if (refused != null) {
                    if (converted) ready.delete();
                    done.accept(refused);
                    return;
                }
                if (converted && temporary) f.delete();
                failWaiting("FAILED");
                waiting = new PrintRequest(ready, title == null ? f.getName() : title,
                        image, temporary || converted, done);
                final long mine = ++attempt;
                HaleyAssistantSessionService.away(true); // the card would cover the preview
                try {
                    c.startActivity(new Intent(c, Print.class).putExtra("attempt", mine)
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_MULTIPLE_TASK | Intent.FLAG_ACTIVITY_NO_ANIMATION));
                } catch (RuntimeException blocked) {
                    failWaiting("FAILED");
                    HaleyAssistantSessionService.away(false);
                    return;
                }
                main.postDelayed(() -> {
                    if (mine == attempt && waiting != null) {
                        failWaiting("FAILED");
                        HaleyAssistantSessionService.away(false);
                    }
                }, 5000);
            });
        });
    }

    private static void failWaiting(String reason) {
        PrintRequest w = waiting;
        waiting = null;
        if (w != null) {
            w.discard();
            w.reply().accept(reason);
        }
    }
    private static boolean starts(File f, String mark) throws IOException {
        byte[] b = new byte[mark.length()];
        try (InputStream in = new FileInputStream(f)) { return in.read(b) == b.length && new String(b, StandardCharsets.ISO_8859_1).equals(mark); }
    }

    private static boolean isPicture(File f) {
        BitmapFactory.Options o = new BitmapFactory.Options();
        o.inJustDecodeBounds = true;
        BitmapFactory.decodeFile(f.getPath(), o);
        return o.outWidth > 0 && o.outHeight > 0;
    }

    /** Plain words as pages, or null when the file is not text. */
    private static File textPages(Context c, File f) throws IOException {
        if (f.length() > 1_000_000) return null;
        byte[] pdf = com.privateagent.private_agent.HaleyTextPdf.INSTANCE.make(Files.readAllBytes(f.toPath()));
        if (pdf == null) return null;
        File out = File.createTempFile("print", ".pdf", c.getCacheDir());
        try (OutputStream o = new FileOutputStream(out)) { o.write(pdf); }
        return out;
    }

    /** Holds Android's print window, which may only come from a screen. Nothing of its own is drawn. */
    public static final class Print extends Activity {
        private long mine;
        private PrintRequest request;

        @Override protected void onCreate(Bundle saved) {
            super.onCreate(saved);
            mine = getIntent().getLongExtra("attempt", -1);
            // A restored or late activity has no live native authorization.
            if (saved != null || mine != attempt || waiting == null) { finish(); return; }
            if (printLocked(this)) {
                failWaiting("LOCKED");
                finish();
                return;
            }
            request = waiting;
            waiting = null;
            try {
                getSystemService(PrintManager.class).print(request.title(),
                        new Pages(this, request.file(), request.title(), request.picture(), this::finish), null);
                request.reply().accept("OK");
            } catch (RuntimeException refused) {
                request.reply().accept("FAILED");
                finish();
            }
        }

        @Override protected void onDestroy() {
            if (request != null) request.discard();
            if (isFinishing() && mine == attempt && waiting == null) HaleyAssistantSessionService.away(false);
            super.onDestroy();
        }
    }
    /** One PDF as it is, or one picture fitted to the paper the owner picks. */
    private static final class Pages extends PrintDocumentAdapter {
        private final Context c;
        private final File file;
        private final String title;
        private final boolean picture;
        private final Runnable over;
        private PrintAttributes paper;

        Pages(Context c, File file, String title, boolean picture, Runnable over) {
            this.c = c; this.file = file; this.title = title; this.picture = picture; this.over = over;
        }

        @Override public void onLayout(PrintAttributes before, PrintAttributes now, CancellationSignal stop, LayoutResultCallback told, Bundle extras) {
            if (stop.isCanceled() || printLocked(c)) { told.onLayoutCancelled(); return; }
            paper = now;
            PrintDocumentInfo.Builder b = new PrintDocumentInfo.Builder(title)
                    .setContentType(picture ? PrintDocumentInfo.CONTENT_TYPE_PHOTO : PrintDocumentInfo.CONTENT_TYPE_DOCUMENT)
                    .setPageCount(picture ? 1 : PrintDocumentInfo.PAGE_COUNT_UNKNOWN);
            told.onLayoutFinished(b.build(), picture && !now.equals(before));
        }

        @Override public void onWrite(PageRange[] pages, ParcelFileDescriptor to, CancellationSignal stop, WriteResultCallback told) {
            final PrintAttributes on = paper;
            work.execute(() -> {
                if (stop.isCanceled() || printLocked(c)) {
                    try { to.close(); } catch (IOException ignored) {}
                    main.post(told::onWriteCancelled);
                    return;
                }
                String wrong = null;
                try (OutputStream out = new FileOutputStream(to.getFileDescriptor())) {
                    if (picture) picture(on, out);
                    else try (InputStream in = new FileInputStream(file)) {
                        byte[] b = new byte[64 * 1024];
                        for (int n; (n = in.read(b)) > 0 && !stop.isCanceled() && !printLocked(c); ) out.write(b, 0, n);
                    }
                } catch (IOException | RuntimeException | OutOfMemoryError failed) { wrong = "Haley could not read that file."; }
                final String said = wrong;
                main.post(() -> {
                    if (stop.isCanceled() || printLocked(c)) told.onWriteCancelled();
                    else if (said != null) told.onWriteFailed(said);
                    else told.onWriteFinished(new PageRange[] {PageRange.ALL_PAGES});
                });
            });
        }

        private void picture(PrintAttributes on, OutputStream out) throws IOException {
            BitmapFactory.Options o = new BitmapFactory.Options();
            o.inJustDecodeBounds = true;
            BitmapFactory.decodeFile(file.getPath(), o);
            o.inSampleSize = 1;
            while (Math.max(o.outWidth, o.outHeight) / o.inSampleSize > 4000) o.inSampleSize *= 2;
            o.inJustDecodeBounds = false;
            Bitmap b = BitmapFactory.decodeFile(file.getPath(), o);
            if (b == null) throw new IOException("not a picture");
            int turn = switch (new ExifInterface(file.getPath()).getAttributeInt(ExifInterface.TAG_ORIENTATION, 1)) {
                case 3 -> 180; case 6 -> 90; case 8 -> 270; default -> 0;
            };
            if (turn != 0) {
                Matrix m = new Matrix();
                m.postRotate(turn);
                b = Bitmap.createBitmap(b, 0, 0, b.getWidth(), b.getHeight(), m, true);
            }
            PrintedPdfDocument pdf = new PrintedPdfDocument(c, on);
            try {
                PdfDocument.Page page = pdf.startPage(0);
                RectF room = new RectF(page.getInfo().getContentRect());
                Matrix fit = new Matrix();
                fit.setRectToRect(new RectF(0, 0, b.getWidth(), b.getHeight()), room, Matrix.ScaleToFit.CENTER);
                page.getCanvas().drawBitmap(b, fit, new Paint(Paint.FILTER_BITMAP_FLAG));
                pdf.finishPage(page);
                pdf.writeTo(out);
            } finally { pdf.close(); b.recycle(); }
        }

        @Override public void onFinish() { over.run(); }
    }
}
