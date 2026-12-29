package com.local.haley.agent;

import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.os.BatteryManager;

import java.util.HashMap;
import java.util.Locale;
import java.util.Map;
import java.util.regex.Pattern;

/** Shared read-only battery measurements for Haley's HUD and wake card. */
public final class HaleyChargingTelemetry {
    private static final Pattern ASK = Pattern.compile(
        "^(?:(?:please|show(?: me)?|tell me|read(?: me)?|check|what(?: is|'s|s)|give me) )*"
        + "(?:(?:my|the|this|phone|battery|my phone's|my phone) )?"
        + "(?:charging (?:telemetry|stats|details|power|wattage)|battery voltage|"
        + "how many watts (?:is (?:my|the|this) phone charging at|is (?:the )?battery using))"
        + "(?: right now| now| please)?[.?!]*$", Pattern.CASE_INSENSITIVE);

    private HaleyChargingTelemetry() {}

    static boolean wants(String words) {
        return words != null && words.length() <= 160 && ASK.matcher(words.trim()).matches();
    }

    public static Map<String, Object> read(Context context) {
        BatteryManager manager = context.getSystemService(BatteryManager.class);
        Intent battery = context.registerReceiver(null, new IntentFilter(Intent.ACTION_BATTERY_CHANGED));
        int level = manager == null ? -1 : manager.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY);
        if ((level < 0 || level > 100) && battery != null) {
            int n = battery.getIntExtra(BatteryManager.EXTRA_LEVEL, -1);
            int max = battery.getIntExtra(BatteryManager.EXTRA_SCALE, -1);
            if (n >= 0 && n <= max && max > 0) level = Math.round(n * 100f / max);
        }
        int status = battery == null ? -1 : battery.getIntExtra(BatteryManager.EXTRA_STATUS, -1);
        int mv = battery == null ? -1 : battery.getIntExtra(BatteryManager.EXTRA_VOLTAGE, -1);
        int temp = battery == null ? Integer.MIN_VALUE
            : battery.getIntExtra(BatteryManager.EXTRA_TEMPERATURE, Integer.MIN_VALUE);
        int ua = manager == null ? Integer.MIN_VALUE : manager.getIntProperty(BatteryManager.BATTERY_PROPERTY_CURRENT_NOW);
        int plugged = battery == null ? -1 : battery.getIntExtra(BatteryManager.EXTRA_PLUGGED, -1);
        Map<String, Object> out = new HashMap<>();
        Boolean charging = switch (status) {
            case BatteryManager.BATTERY_STATUS_CHARGING -> true;
            case BatteryManager.BATTERY_STATUS_FULL, BatteryManager.BATTERY_STATUS_DISCHARGING,
                 BatteryManager.BATTERY_STATUS_NOT_CHARGING -> false;
            default -> null;
        };
        if (charging != null) out.put("isCharging", charging);
        if (status == BatteryManager.BATTERY_STATUS_FULL) out.put("isFull", true);
        if (level >= 0 && level <= 100) out.put("batteryLevel", level);
        if (mv > 0) out.put("voltageMv", mv);
        if (ua != Integer.MIN_VALUE) out.put("currentMa", ua / 1000);
        if (temp != Integer.MIN_VALUE) out.put("temperatureC", temp / 10d);
        Double watts = power(mv, ua);
        if (watts != null) out.put("wattage", watts);
        String type = switch (plugged) {
            case BatteryManager.BATTERY_PLUGGED_AC -> "wall power";
            case BatteryManager.BATTERY_PLUGGED_USB -> "USB";
            case BatteryManager.BATTERY_PLUGGED_WIRELESS -> "wireless power";
            case 0 -> "unplugged";
            default -> null;
        };
        if (type != null) out.put("chargeType", type);
        out.put("timestamp", System.currentTimeMillis());
        return out;
    }

    static Double power(int millivolts, int microamps) {
        return millivolts > 0 && microamps != Integer.MIN_VALUE
                ? millivolts / 1000d * (microamps / 1_000_000d) : null;
    }

    static String describe(Map<String, Object> report) {
        Object charging = report.get("isCharging");
        String state = Boolean.TRUE.equals(report.get("isFull")) ? "The battery is full."
            : Boolean.TRUE.equals(charging) ? "The battery is charging."
            : Boolean.FALSE.equals(charging) ? "The battery is not charging."
            : "I couldn't read the charging state.";
        String level = report.get("batteryLevel") instanceof Number n
            ? " Battery is at " + n.intValue() + " percent." : "";
        String source = report.get("chargeType") instanceof String s ? " Power source: " + s + "." : "";
        String volts = report.get("voltageMv") instanceof Number n
            ? String.format(Locale.US, " Battery voltage is %.2f volts.", n.doubleValue() / 1000d)
            : " I couldn't read battery voltage.";
        String watts = report.get("wattage") instanceof Number n && Double.isFinite(n.doubleValue())
            ? String.format(Locale.US, " Net battery power is %.1f watts.", n.doubleValue())
            : " I couldn't read battery power.";
        return state + level + source + volts + watts;
    }
}
