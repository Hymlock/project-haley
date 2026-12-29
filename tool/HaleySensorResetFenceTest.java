package com.local.haley.agent;

public final class HaleySensorResetFenceTest {
    private static void check(boolean yes, String why) {
        if (!yes) throw new AssertionError(why);
    }

    public static void main(String[] args) throws Exception {
        // Includes callback-based, polled, linked and cached-location sources.
        String[] streams = {"steps_total", "pickups", "light_lux", "heading_deg", "pressure_hpa",
                "camera_bpm", "battery_pct", "gatt_bpm", "lat", "lon", "speed_ms",
                "wifi_rssi", "health_steps", "sound_doorbell", "screen_on"};
        int checks = 0;
        for (String key : streams) {
            HaleySensorResetFence f = new HaleySensorResetFence(10);
            check(!f.accepts(key, 9), key + ": cached data from the previous process stays out");
            check(f.accepts(key, 49), key + ": fresh source starts open");
            long reset = f.reset(key, 50);
            check(!f.accepts(key, 49), key + ": old observed sample cannot be delivered later");
            check(f.accepts(key, 51), key + ": actual new samples may continue");
            for (String neighbor : streams) {
                if (!neighbor.equals(key)) check(f.accepts(neighbor, 49), key + " did not close " + neighbor);
            }
            check(f.reset(key, 60) == 60, key + ": second reset advances cut");
            check(!f.isAt(key, reset), key + ": superseded reset signal is rejected");
            check(f.reset(key, 55) == 60, key + ": old receiver cannot move boundary backwards");
            check(!f.accepts(key, 59) && f.accepts(key, 60), key + ": only current generation");
            checks += 8 + streams.length - 1;
        }
        HaleySensorResetFence replyFence = new HaleySensorResetFence(10);
        java.util.Map<String, Object> late = java.util.Map.of("t", 20L, "earlier", true,
                "steps_total", 3191, "light_lux", 73);
        replyFence.reset("steps_total", 25);
        check(replyFence.currentColumns(late, 24).equals(
                java.util.Map.of("t", 20L, "earlier", true, "light_lux", 73)),
                "late MethodChannel response retains its metadata and unrelated readings");
        check(replyFence.currentColumns(late, 25).equals(late),
                "a fresh query is allowed after the reset boundary");
        HaleySensorResetFence reregistered = new HaleySensorResetFence(10);
        reregistered.reset("light_lux", 100);
        // A newly registered listener can get the last on-change measurement immediately.
        // Both callbacks can carry 73 lux; their acquisition timestamps decide, not arrival.
        java.util.Map<String, Object> sameLux = java.util.Map.of("t", 20L, "light_lux", 73);
        check(!reregistered.accepts("light_lux", 99), "a newly joined listener cannot publish cached lux");
        check(!reregistered.currentColumns(sameLux, 99).containsKey("light_lux"),
                "a cached gauge column cannot repopulate history/export replies");
        check(reregistered.accepts("light_lux", 101), "a new observation of the same lux is valid");
        check(reregistered.currentColumns(sameLux, 101).equals(sameLux), "fresh identical lux is exportable");
        java.util.concurrent.atomic.AtomicBoolean unlocked = new java.util.concurrent.atomic.AtomicBoolean(true);
        java.util.concurrent.atomic.AtomicReference<String> selected = new java.util.concurrent.atomic.AtomicReference<>("sensor-a");
        java.util.concurrent.atomic.AtomicInteger effects = new java.util.concurrent.atomic.AtomicInteger();
        HaleySensorResetFence.Effect<String> effect = ready -> {
            check("verified store".equals(ready), "erase receives its exact prepared store");
            effects.incrementAndGet();
            return "erased";
        };
        check("locked".equals(HaleySensorResetFence.afterPreparation(unlocked::get, selected::get,
                "sensor-a", () -> { unlocked.set(false); return "verified store"; }, effect)),
                "phone locked during storage open: do not start reset or delete history");
        unlocked.set(true);
        check("changed".equals(HaleySensorResetFence.afterPreparation(unlocked::get, selected::get,
                "sensor-a", () -> { selected.set("sensor-b"); return "verified store"; }, effect)),
                "selection changed during storage open: neither device is reset");
        selected.set("sensor-a");
        try {
            HaleySensorResetFence.afterPreparation(unlocked::get, selected::get, "sensor-a",
                    () -> { throw new java.io.IOException("synthetic store failure"); }, effect);
            throw new AssertionError("storage failure must stop before the effect");
        } catch (java.io.IOException expected) {
            check(effects.get() == 0, "failed preparation must leave live state and storage untouched");
        }
        check("erased".equals(HaleySensorResetFence.afterPreparation(unlocked::get, selected::get,
                "sensor-a", () -> "verified store", effect)) && effects.get() == 1,
                "current unlocked approval and paired selection perform one exact effect");
        int guardedEffects = 0;
        StringBuilder missed = new StringBuilder();
        for (boolean deviceLocked : new boolean[] {false, true}) {
            for (boolean keyguardShowing : new boolean[] {false, true}) {
                final boolean allow = HaleySensorResetFence.mutationAllowed(deviceLocked, keyguardShowing);
                if (allow != (!deviceLocked && !keyguardShowing)) {
                    missed.append("credential locked=").append(deviceLocked)
                          .append(", visible keyguard=").append(keyguardShowing).append("; ");
                }
                if (allow) guardedEffects++;
            }
        }
        var showing = new java.util.concurrent.atomic.AtomicBoolean(false);
        final int priorEffects = effects.get();
        final String lockedByDisplay = HaleySensorResetFence.afterPreparation(
                () -> HaleySensorResetFence.mutationAllowed(false, showing.get()), selected::get,
                "sensor-a", () -> { showing.set(true); return "verified store"; }, effect);
        if (!"locked".equals(lockedByDisplay) || effects.get() != priorEffects) {
            missed.append("visible keyguard during storage open still reaches erase; ");
        }
        check(missed.length() == 0 && guardedEffects == 1, missed.toString());
        System.out.println((checks + 16) + " stream-scoped reset checks passed");
    }
}
