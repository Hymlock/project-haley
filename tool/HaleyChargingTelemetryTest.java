package com.local.haley.agent;
import java.util.Map;
final class HaleyChargingTelemetryTest {
    public static void main(String[] args) {
        for (String words : new String[]{"show charging telemetry", "what's the battery voltage?", "check my charging stats", "how many watts is my phone charging at"})
            if (!HaleyChargingTelemetry.wants(words)) throw new AssertionError(words);
        for (String words : new String[]{"what is charging telemetry for a car", "set battery voltage", "is the phone charging", "show charging telemetry and call someone"})
            if (HaleyChargingTelemetry.wants(words)) throw new AssertionError(words);
        if (HaleyChargingTelemetry.power(4200, Integer.MIN_VALUE) != null
                || HaleyChargingTelemetry.power(0, 1000000) != null
                || HaleyChargingTelemetry.power(4200, 0) != 0.0) throw new AssertionError("power sentinel");
        if (!HaleyDeviceFacts.hardwareAsked("show hardware diagnostics")
                || HaleyDeviceFacts.hardwareAsked("write a report on phone specs"))
            throw new AssertionError("hardware route");
        if (!HaleyDeviceFacts.describeHardware(Map.of()).contains("couldn't read the battery level"))
            throw new AssertionError("missing hardware");
        String full = HaleyChargingTelemetry.describe(Map.of("isFull", true, "voltageMv", 4200));
        if (!full.contains("full") || !full.contains("4.20 volts") || !full.contains("couldn't read battery power"))
            throw new AssertionError(full);
    }
}
