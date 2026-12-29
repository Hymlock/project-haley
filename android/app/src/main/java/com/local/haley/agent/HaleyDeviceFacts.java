package com.local.haley.agent;

import android.app.ActivityManager;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.os.BatteryManager;
import android.os.Environment;
import android.os.StatFs;

import java.util.HashMap;
import java.util.Locale;
import java.util.Map;
import java.util.regex.Pattern;

import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodChannel;

/**
 * Real readings of the phone itself: storage, battery, memory. Needs no screen and no permission.
 *
 * These figures are never left to the chat model (it once said 150 GB free when 80 were).
 * {@link #answer} is used by the wake panel; the channel serves Haley's own screen and the
 * headless engine.
 */
public final class HaleyDeviceFacts {
    private static final String CHANNEL = "com.local.haley/device_facts";
    private static final Pattern STORAGE = Pattern.compile(
            "\\b(storage|disk space|free space|space (is |do i have )?(left|free)|space on (my|the|this) phone|"
            + "how much space|gigabytes? (are |is )?(free|left))\\b", Pattern.CASE_INSENSITIVE);
    /** Not the free-space reading: what uses it, Haley's own share, a folder, cleanup (files answer). */
    private static final Pattern STORAGE_ELSEWHERE = Pattern.compile(
            "\\b(taking|(?:is|are|s) using|using (?:up|my|all)|eating|breakdown|biggest|largest|clean|free up|haley|folder|storage go|space go)\\b", Pattern.CASE_INSENSITIVE);
    private static final Pattern SETTING = Pattern.compile(
            "^\\s*(?:please |haley,? )?(?:turn (?:on|off)|switch (?:on|off)|start|stop|enable|disable|set up|(?:tell me|let me know) (?:when|if (?=.*\\b(?:goes|gets|drops|falls|rises|over|under|above|below)\\b))|warn me|alert me)\\b",
            Pattern.CASE_INSENSITIVE);
    private static final Pattern BATTERY = Pattern.compile(
            // Battery saver is a switch, not a reading.
            "\\b(battery(?! (?:saver|saving|settings|health|usage|optimi))|how much charge|is (my|the) phone charging|charge (is )?left)\\b", Pattern.CASE_INSENSITIVE);
    private static final Pattern MEMORY = Pattern.compile(
            "\\b(how much (ram|memory)|(ram|memory) (is |do i have )?(free|left|available|used)|free (ram|memory))\\b",
            Pattern.CASE_INSENSITIVE);

    private static final Pattern NETWORK = Pattern.compile(
            "^(?:(?:please |tell me )?)(?:am i (?:online|connected to (?:the internet|wi-?fi))"
            + "|is (?:my |the |this )?(?:phone |device )?(?:wi-?fi|internet) connected"
            + "|is (?:my |the |this )?(?:phone|device) (?:online|connected to (?:wi-?fi|the internet))"
            + "|(?:what(?:'s|s| is) (?:my |the )?)?(?:network|internet|wi-?fi) (?:status|connection)"
            + ")(?: right now| now)?[?.! ]*$", Pattern.CASE_INSENSITIVE);
    private static final Pattern TEMPERATURE = Pattern.compile(
            "^(?:(?:please |tell me |what(?:'s|s| is) )*)(?:(?:my|the|this) )?"
            + "(?:(?:phone |device )?battery temperature)(?: right now| now)?[?.! ]*$",
            Pattern.CASE_INSENSITIVE);

    /** "How hot is my phone": the battery's temperature is the phone's own reading. */
    private static final Pattern PHONE_HOT = Pattern.compile(
            "^(?:(?:please |tell me )*)(?:how (?:hot|warm) is (?:my|the|this) phone|is (?:my|the|this) phone (?:too )?(?:hot|warm|overheating)"
            + "|what(?:'s|s| is) (?:my|the) phone(?:'s|s)? temperature)(?: right now| now)?[?.! ]*$", Pattern.CASE_INSENSITIVE);

    private static String network(Context context, String words) {
        android.net.ConnectivityManager service = context.getSystemService(android.net.ConnectivityManager.class);
        if (service == null) return "I couldn't read the network connection.";
        android.net.Network active = service.getActiveNetwork();
        if (active == null) return "Android reports no active default network.";
        android.net.NetworkCapabilities flags = service.getNetworkCapabilities(active);
        if (flags == null) return "I couldn't read the active network connection.";
        boolean wifi = flags.hasTransport(android.net.NetworkCapabilities.TRANSPORT_WIFI);
        boolean validated = flags.hasCapability(android.net.NetworkCapabilities.NET_CAPABILITY_VALIDATED);
        String transport = wifi ? "Android reports Wi-Fi as the active network."
                : words.toLowerCase(Locale.ROOT).matches(".*wi-?fi.*") ? "Wi-Fi is not the active network."
                : "Android reports an active network.";
        return transport + (validated ? " Android has verified internet access on it."
                : " Android has not verified internet access on it.");
    }

    private static String temperature(Context context) {
        Intent battery = context.registerReceiver(null, new IntentFilter(Intent.ACTION_BATTERY_CHANGED));
        int raw = battery == null ? Integer.MIN_VALUE
                : battery.getIntExtra(BatteryManager.EXTRA_TEMPERATURE, Integer.MIN_VALUE);
        return raw == Integer.MIN_VALUE ? "I couldn't read battery temperature."
                : String.format(Locale.US, "Battery temperature is %.1f degrees Celsius.", raw / 10d);
    }

    private static final Pattern IP = Pattern.compile(
            "^(?:(?:please |tell me |show me )*)(?:what(?:'s|s| is) )?(?:(?:my|the|this) )?(?:phone(?:'s|s)? |local |wi-?fi )*ip(?: address| number)?(?: of (?:my|the|this) phone)?(?: right now| now)?[?.! ]*$",
            Pattern.CASE_INSENSITIVE);
    private static final Pattern ANDROID = Pattern.compile(
            "^(?:(?:please |tell me )*)(?:(?:what|which)(?:'s|s| is)? )?(?:(?:my|the|this) )?(?:version of android|android version)"
            + "(?: (?:is (?:this|it|on this|on my phone)|am i (?:on|running|using)|do i have|does (?:this|my) phone (?:have|run|use)|is (?:this|my) phone (?:on|running|using)|is (?:this|my) phone))?[?.! ]*$",
            Pattern.CASE_INSENSITIVE);

    /** The phone's own address on the network it is using now; nothing is asked of any server. */
    private static String ip(Context context, String words) {
        android.app.KeyguardManager guard = context.getSystemService(android.app.KeyguardManager.class);
        if (guard == null || guard.isDeviceLocked() || guard.isKeyguardLocked()) {
            return "Unlock your phone to check its local network address.";
        }
        android.net.ConnectivityManager service = context.getSystemService(android.net.ConnectivityManager.class);
        if (service == null) return "I could not read the local network address.";
        android.net.Network active = service.getActiveNetwork();
        if (active == null) return "Android reports no active default network.";
        android.net.LinkProperties link = service.getLinkProperties(active);
        android.net.NetworkCapabilities caps = service.getNetworkCapabilities(active);
        if (!active.equals(service.getActiveNetwork())) return "The active network changed. Ask again.";
        if (guard.isDeviceLocked() || guard.isKeyguardLocked()) {
            return "Unlock your phone to check its local network address.";
        }
        boolean wifiAsked = words.toLowerCase(Locale.ROOT).matches(".*wi-?fi.*");
        boolean vpn = caps != null && caps.hasTransport(android.net.NetworkCapabilities.TRANSPORT_VPN);
        if (wifiAsked && (caps == null || vpn || !caps.hasTransport(android.net.NetworkCapabilities.TRANSPORT_WIFI))) {
            return "I could not verify a Wi-Fi address on the active connection.";
        }
        java.util.List<java.net.InetAddress> addresses = new java.util.ArrayList<>();
        if (link != null) for (android.net.LinkAddress a : link.getLinkAddresses()) addresses.add(a.getAddress());
        String address = HaleyLocalAddress.select(addresses);
        if (address == null) return "Android did not report a usable local address on the active connection.";
        return "This phone's local address on " + (vpn ? "its active VPN" : "its active network") + " is " + address + ".";
    }

    private static final Pattern HARDWARE = Pattern.compile(
        "^(?:(?:please|show(?: me)?|tell me|read|check|give me|what are|what(?: is|'s)) )*"
        + "(?:(?:the|my|this) )?(?:hardware diagnostics|system diagnostics|phone specs|phone's specs|device specs)"
        + "(?: now| right now| please)?[.?!]*$", Pattern.CASE_INSENSITIVE);

    static boolean hardwareAsked(String said) {
        return said != null && said.length() <= 160 && HARDWARE.matcher(said.trim()).matches();
    }

    /** The same real report for the foreground diagnostics UI and a read-only wake answer. */
    public static Map<String, Object> hardware(Context context) {
        Map<String, Object> facts = read(context);
        Map<String, Object> battery = HaleyChargingTelemetry.read(context);
        Map<String, Object> report = new HashMap<>();
        report.put("androidVersion", "Android " + android.os.Build.VERSION.RELEASE
                + " (API " + android.os.Build.VERSION.SDK_INT + ")");
        report.put("manufacturer", android.os.Build.MANUFACTURER);
        report.put("model", android.os.Build.MODEL);
        report.put("device", android.os.Build.DEVICE);
        if (facts.get("ramTotal") instanceof Number ram && facts.get("ramFree") instanceof Number free) {
            int total = (int)(ram.longValue() / (1024 * 1024));
            int avail = (int)(free.longValue() / (1024 * 1024));
            report.put("totalRamMb", total); report.put("availRamMb", avail);
            report.put("usedRamMb", total - avail);
        }
        if (facts.get("storageTotal") instanceof Number rom && facts.get("storageFree") instanceof Number free) {
            long total = Math.round(rom.doubleValue() / (1024d * 1024 * 1024));
            long avail = Math.round(free.doubleValue() / (1024d * 1024 * 1024));
            report.put("totalRomGb", total); report.put("freeRomGb", avail);
            report.put("usedRomGb", total - avail);
        }
        if (battery.containsKey("batteryLevel")) report.put("batteryLevel", battery.get("batteryLevel"));
        if (battery.containsKey("isCharging")) report.put("isCharging", battery.get("isCharging"));
        if (battery.containsKey("temperatureC")) report.put("batteryTempC", battery.get("temperatureC"));
        return report;
    }

    static String describeHardware(Map<String, Object> r) {
        String name = r.get("model") instanceof String model && !model.isBlank() ? model : "This phone";
        String version = r.get("androidVersion") instanceof String android ? " runs " + android : "";
        String ram = r.get("availRamMb") instanceof Number free && r.get("totalRamMb") instanceof Number total
                ? String.format(Locale.US, " Memory: %.1f of %.1f gibibytes available.", free.doubleValue() / 1024, total.doubleValue() / 1024)
                : " I couldn't read available memory.";
        String storage = r.get("freeRomGb") instanceof Number free && r.get("totalRomGb") instanceof Number total
                ? " Internal storage: " + free.longValue() + " of " + total.longValue() + " gibibytes available."
                : " I couldn't read available internal storage.";
        String power = r.get("batteryLevel") instanceof Number n ? " Battery is at " + n.intValue() + " percent."
                : " I couldn't read the battery level.";
        return name + version + "." + ram + storage + power;
    }

    private HaleyDeviceFacts() {}

    private static final java.util.Set<String> READABLE = new java.util.HashSet<>(java.util.Arrays.asList(
            "global wifi_on", "global bluetooth_on", "global airplane_mode_on", "global low_power", "global zen_mode",
            "system accelerometer_rotation", "system screen_brightness", "system screen_brightness_mode"));

    /**
     * A phone switch read by the app itself. The shell's "settings get" is refused when the shell
     * runs as the app (owner's phone, Dec 10: Bluetooth "reply was not clear" both ways), and
     * these few need no permission to read. Takes the same words the shell check uses; null when
     * it is not one of them or cannot be read.
     */
    static String setting(Context context, String check) {
        try {
            String c = check == null ? "" : check.trim();
            if (c.equals("cmd location is-location-enabled")) {
                android.location.LocationManager lm = (android.location.LocationManager) context.getSystemService(Context.LOCATION_SERVICE);
                return lm == null ? null : String.valueOf(lm.isLocationEnabled());
            }
            if (!c.startsWith("settings get ")) return null;
            String key = c.substring("settings get ".length()).trim();
            if (!READABLE.contains(key)) return null;
            String name = key.substring(key.indexOf(' ') + 1);
            android.content.ContentResolver r = context.getContentResolver();
            return key.startsWith("global ") ? android.provider.Settings.Global.getString(r, name) : android.provider.Settings.System.getString(r, name);
        } catch (RuntimeException e) {
            return null;
        }
    }

    public static void register(Context context, BinaryMessenger messenger) {
        final Context app = context.getApplicationContext();
        new MethodChannel(messenger, CHANNEL).setMethodCallHandler((call, result) -> {
            switch (call.method) {
                case "read": result.success(read(app)); break;
                case "answer": result.success(answer(app, String.valueOf(call.arguments))); break;
                case "setting": result.success(setting(app, String.valueOf(call.arguments))); break;
                default: result.notImplemented();
            }
        });
    }

    /** storageFree/storageTotal/ramFree/ramTotal in bytes, batteryPercent (-1 unknown), charging. */
    static Map<String, Object> read(Context context) {
        Map<String, Object> out = new HashMap<>();
        try {
            StatFs data = new StatFs(Environment.getDataDirectory().getPath());
            out.put("storageFree", data.getAvailableBytes());
            out.put("storageTotal", data.getTotalBytes());
        } catch (RuntimeException unreadable) { /* left out: the caller says it could not read it */ }
        ActivityManager manager = context.getSystemService(ActivityManager.class);
        if (manager != null) {
            ActivityManager.MemoryInfo memory = new ActivityManager.MemoryInfo();
            manager.getMemoryInfo(memory);
            out.put("ramFree", memory.availMem);
            out.put("ramTotal", memory.totalMem);
        }
        Intent battery = context.registerReceiver(null, new IntentFilter(Intent.ACTION_BATTERY_CHANGED));
        int percent = -1;
        boolean charging = false;
        if (battery != null) {
            int level = battery.getIntExtra(BatteryManager.EXTRA_LEVEL, -1);
            int scale = battery.getIntExtra(BatteryManager.EXTRA_SCALE, -1);
            if (level >= 0 && scale > 0 && level <= scale) percent = Math.round(level * 100f / scale);
            int status = battery.getIntExtra(BatteryManager.EXTRA_STATUS, -1);
            charging = status == BatteryManager.BATTERY_STATUS_CHARGING || status == BatteryManager.BATTERY_STATUS_FULL;
        }
        out.put("batteryPercent", percent);
        out.put("charging", charging);
        return out;
    }

    static String answerInstant(Context context, HaleyInstantFacts.Ask ask) {
        if (ask == HaleyInstantFacts.Ask.NONE) return null;
        if (ask == HaleyInstantFacts.Ask.DATE) {
            String date = new java.text.SimpleDateFormat("EEEE, MMMM d, yyyy", Locale.getDefault())
                    .format(new java.util.Date());
            return "Today is " + date + ".";
        }
        if (ask == HaleyInstantFacts.Ask.MEDIA_VOLUME) {
            android.media.AudioManager audio = context.getSystemService(android.media.AudioManager.class);
            if (audio == null) return "I couldn't read the media volume just now.";
            int music = android.media.AudioManager.STREAM_MUSIC;
            int min = android.os.Build.VERSION.SDK_INT >= 28 ? audio.getStreamMinVolume(music) : 0;
            return HaleyInstantFacts.media(audio.getStreamVolume(music), min,
                    audio.getStreamMaxVolume(music), audio.isStreamMute(music));
        }
        Intent battery = context.registerReceiver(null, new IntentFilter(Intent.ACTION_BATTERY_CHANGED));
        if (battery == null) return "I couldn't read the battery just now.";
        if (ask == HaleyInstantFacts.Ask.CHARGING) {
            int status = battery.getIntExtra(BatteryManager.EXTRA_STATUS, BatteryManager.BATTERY_STATUS_UNKNOWN);
            return switch (status) {
                case BatteryManager.BATTERY_STATUS_CHARGING -> "Yes, the phone is charging.";
                case BatteryManager.BATTERY_STATUS_FULL -> "The battery is full.";
                case BatteryManager.BATTERY_STATUS_DISCHARGING, BatteryManager.BATTERY_STATUS_NOT_CHARGING ->
                        "No, the phone isn't charging.";
                default -> "I couldn't tell whether the phone is charging.";
            };
        }
        int level = battery.getIntExtra(BatteryManager.EXTRA_LEVEL, -1);
        int scale = battery.getIntExtra(BatteryManager.EXTRA_SCALE, -1);
        return level < 0 || scale <= 0 || level > scale ? "I couldn't read the battery level just now."
                : "The battery is at " + Math.round(level * 100f / scale) + " percent.";
    }

    private static String gb(Object bytes) {
        double value = ((Number) bytes).doubleValue() / 1_000_000_000d;
        return value >= 10 ? String.valueOf(Math.round(value)) : String.format(Locale.US, "%.1f", value);
    }

    /** A plain question about this phone's own clock or calendar day, and nothing more. */
    static final java.util.regex.Pattern CLOCK = java.util.regex.Pattern.compile(
            "^(?:(?:hey |ok |okay )?(?:haley|jarvis)[, ]+)?(?:what(?:'s|s| is)? (?:the )?(?:time|date|day)(?: is it)?(?: (?:now|right now|today))?"
            + "|what time is it(?: now| right now)?|what day is (?:it|today)|what(?:'s|s| is) today(?:'s|s)?(?: date)?"
            + "|(?:do you (?:know|have) |can you tell me |tell me )(?:what )?(?:the )?(?:time|date)(?: it is| is it)?"
            + "|time|date)[?.! ]*$",
            java.util.regex.Pattern.CASE_INSENSITIVE);

    /** The phone's clock in words a voice can read: "10:19 PM on Sunday, December 6, 2026". */
    static String now() {
        return new java.text.SimpleDateFormat("h:mm a 'on' EEEE, MMMM d, yyyy", Locale.US).format(new java.util.Date());
    }

    /** A spoken answer from a real reading, or null when the words are not about these facts. */
    static String answer(Context context, String said) {
        // "Turn on battery low", "tell me when the battery is under 20": a sensor use or alert
        // to set, not a reading to give now.
        if (SETTING.matcher(said).find()) return null;
        if (hardwareAsked(said)) {
            try { return describeHardware(hardware(context)); }
            catch (RuntimeException unreadable) { return "I couldn't read hardware diagnostics just now."; }
        }
        if (HaleyChargingTelemetry.wants(said)) {
            try { return HaleyChargingTelemetry.describe(HaleyChargingTelemetry.read(context)); }
            catch (RuntimeException unreadable) { return "I couldn't read charging telemetry."; }
        }
        // The time somewhere else comes from the phone's own clock and zone table.
        String elsewhere = HaleyWorldClock.answer(said);
        if (elsewhere != null) return elsewhere;
        if (CLOCK.matcher(said.trim()).matches()) return "It is " + now() + ".";
        var instant = HaleyInstantFacts.classify(said);
        if (instant != HaleyInstantFacts.Ask.NONE) {
            try { return answerInstant(context, instant); }
            catch (RuntimeException failure) { return "I couldn't read that device setting."; }
        }
        if (ANDROID.matcher(said.trim()).matches()) return "This phone runs Android " + android.os.Build.VERSION.RELEASE + ".";
        if (IP.matcher(said.trim()).matches()) {
            try { return ip(context, said); }
            catch (RuntimeException failure) { return "I couldn't read the phone's network address."; }
        }
        if (NETWORK.matcher(said.trim()).matches()) {
            try { return network(context, said); }
            catch (RuntimeException failure) { return "I couldn't read the network connection."; }
        }
        // The phone's sensors: compass, light, air pressure and altitude, room temperature.
        try {
            String sensed = HaleySensorFacts.answer(context, said);
            if (sensed != null) return sensed;
        } catch (RuntimeException failure) { return "I couldn't read that sensor just now."; }
        if (TEMPERATURE.matcher(said.trim()).matches() || PHONE_HOT.matcher(said.trim()).matches()) {
            try { return temperature(context); }
            catch (RuntimeException failure) { return "I couldn't read battery temperature."; }
        }
        boolean storage = STORAGE.matcher(said).find() && !STORAGE_ELSEWHERE.matcher(said).find(), battery = BATTERY.matcher(said).find(),
                memory = MEMORY.matcher(said).find();
        if (!storage && !battery && !memory) return null;
        Map<String, Object> facts;
        try { facts = read(context); }
        catch (RuntimeException failure) { return "I couldn't read those device readings."; }
        StringBuilder out = new StringBuilder();
        if (storage) {
            out.append(facts.containsKey("storageFree")
                    ? "You have " + gb(facts.get("storageFree")) + " gigabytes free out of "
                            + gb(facts.get("storageTotal")) + "."
                    : "I could not read the storage just now.");
        }
        if (battery) {
            int percent = (Integer) facts.get("batteryPercent");
            if (out.length() > 0) out.append(' ');
            out.append(percent < 0 ? "I could not read the battery just now."
                    : "The battery is at " + percent + " percent"
                            + (Boolean.TRUE.equals(facts.get("charging")) ? " and charging." : "."));
        }
        if (memory) {
            if (out.length() > 0) out.append(' ');
            out.append(facts.containsKey("ramFree")
                    ? gb(facts.get("ramFree")) + " gigabytes of memory are free out of " + gb(facts.get("ramTotal")) + "."
                    : "I could not read the memory just now.");
        }
        return out.toString();
    }
}
