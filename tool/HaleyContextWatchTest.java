package com.local.haley.agent;

import java.util.ArrayList;
import java.util.List;

/** Host check of the context rules (javac with android.jar, the Flutter embedding jar and HaleyContextWatch's classes). */
public final class HaleyContextWatchTest {
    static int fails = 0;
    static void check(boolean ok, String what) { if (!ok) { fails++; System.out.println("FAIL " + what); } }

    /** Runs the cover rules a second at a time; each row is {seconds, near, lux}. */
    static List<String> cover(double[][] rows) {
        HaleyContextWatch.Cover c = new HaleyContextWatch.Cover();
        List<String> said = new ArrayList<>();
        long at = 0;
        for (double[] r : rows) {
            c.near(r[1] > 0, at);
            c.lux((float) r[2], at);
            for (long end = at + (long) (r[0] * 1000); at < end; at += 100) {
                Boolean p = c.pocket.settle(at), d = c.dark.settle(at);
                if (p != null) said.add(p ? "in" : "out");
                if (d != null) said.add(d ? "dark" : "light");
            }
        }
        return said;
    }

    /** Steps at [perSecond] for [seconds]; returns everything said, and the state carries on. */
    static long walk(HaleyContextWatch.Gait g, long from, double perSecond, double seconds, List<String> said) {
        long at = from, gap = (long) (1000 / perSecond);
        for (long end = from + (long) (seconds * 1000); at < end; at += gap) {
            String s = g.step(at);
            if (s != null) said.add(s);
        }
        return at;
    }

    static boolean fall(double[] mags) {
        HaleyContextWatch.Fall f = new HaleyContextWatch.Fall();
        long at = 0;
        for (double m : mags) {
            at += 200;
            if (f.see(m, at)) return true;
        }
        // Stillness after the samples: hold the last one for thirty seconds.
        for (long t = at; t < at + 30_000; t += 200) if (f.see(mags[mags.length - 1], t)) return true;
        return false;
    }

    public static void main(String[] a) {
        check(fall(new double[]{9.8, 1.0, 35.0, 9.8, 9.9, 9.7}), "free fall, hit, then still is a fall");
        check(fall(new double[]{9.8, 40.0, 9.8, 9.9, 9.7}), "a hard hit then still is a fall");
        check(!fall(new double[]{9.8, 40.0, 20.0, 15.0, 16.0}), "dropped and picked up again is not a fall");
        check(!fall(new double[]{9.8, 12.0, 11.0, 9.9, 9.8}), "a bump is not a fall");
        check(!fall(new double[]{9.8, 9.9, 9.7, 9.8}), "lying still is not a fall");
        HaleyContextWatch.PastThenBack washer = new HaleyContextWatch.PastThenBack(180_000);
        boolean fired = false;
        for (long t = 0; t <= 180_000; t += 1000) fired |= washer.see(true, t);
        check(!fired, "washer: still shaking at three minutes, nothing fired");
        check(!washer.see(false, 190_000), "washer: just back, not yet settled");
        check(washer.see(false, 205_000), "washer: back and settled fires");
        check(!washer.see(false, 220_000), "washer: one alert per completed cycle");
        for (long t = 300_000; t <= 480_000; t += 1000) washer.see(true, t);
        check(!washer.see(false, 490_000), "washer: second cycle settles before alerting");
        check(washer.see(false, 505_000), "washer: second full cycle is not silently missed");
        check(!washer.see(false, 520_000), "washer: staying quiet does not duplicate the second alert");
        HaleyContextWatch.PastThenBack bounce = new HaleyContextWatch.PastThenBack(180_000);
        bounce.see(true, 0);
        bounce.see(true, 180_000);
        check(!bounce.see(false, 181_000), "washer: brief quiet is not completion");
        bounce.see(true, 187_000);
        check(!bounce.see(false, 190_000), "washer: quiet timer resets when movement returns");
        check(bounce.see(false, 201_000), "washer: continuously quiet now fires");
        HaleyContextWatch.PastThenBack burst = new HaleyContextWatch.PastThenBack(180_000);
        for (long t = 0; t < 30_000; t += 1000) burst.see(true, t);
        check(!burst.see(false, 60_000) && !burst.see(false, 300_000), "washer: a short burst never fires");
        check(cover(new double[][]{{20, 0, 300}, {10, 1, 0}, {10, 0, 300}}).equals(List.of("in", "out")), "pocket and back");
        check(cover(new double[][]{{20, 0, 300}, {1, 1, 0}, {20, 0, 300}}).isEmpty(), "a hand passing over");
        check(cover(new double[][]{{20, 0, 300}, {60, 1, 120}}).isEmpty(), "near but lit is not a pocket");
        check(cover(new double[][]{{20, 1, 0}}).isEmpty(), "already in a pocket when watching starts");
        check(cover(new double[][]{{20, 0, 300}, {300, 1, 0}}).equals(List.of("in")), "a pocket is not a dark room");
        check(cover(new double[][]{{20, 0, 300}, {40, 0, 1}, {20, 0, 200}}).equals(List.of("dark", "light")), "lights out and on");
        check(cover(new double[][]{{20, 0, 300}, {10, 0, 1}, {20, 0, 200}}).isEmpty(), "a short shadow");
        check(cover(new double[][]{{20, 0, 300}, {40, 0, 1}, {60, 0, 12}, {60, 0, 2}}).equals(List.of("dark")), "dusk does not flicker");
        check(cover(new double[][]{{60, 0, 0}}).isEmpty(), "already dark when watching starts");

        check(HaleyContextWatch.couldBePocket(new float[]{1, 9, 2}, false), "upright");
        check(HaleyContextWatch.couldBePocket(null, false), "no accelerometer");
        check(!HaleyContextWatch.couldBePocket(new float[]{0, 0, -9.8f}, false), "face down on a table");
        check(!HaleyContextWatch.couldBePocket(new float[]{1, 9, 2}, true), "at the ear in a call");

        List<String> said = new ArrayList<>();
        HaleyContextWatch.Gait g = new HaleyContextWatch.Gait();
        long t = walk(g, 1000, 1.8, 60, said);
        check(said.equals(List.of("starts walking")), "walking " + said);
        check(g.rest(t + 20_000) == null, "a pause at a crossing");
        t = walk(g, t + 20_000, 1.8, 30, said);
        check(said.equals(List.of("starts walking")), "the same walk goes on " + said);
        check("stops".equals(g.rest(t + 46_000)), "walk over");
        check(g.rest(t + 90_000) == null, "said once");
        said.clear();
        g = new HaleyContextWatch.Gait();
        t = walk(g, 1000, 2.8, 40, said);
        check(said.equals(List.of("starts running")), "running " + said);
        walk(g, t, 1.7, 40, said);
        check(said.equals(List.of("starts running")), "slowing to a walk is not news " + said);
        said.clear();
        walk(new HaleyContextWatch.Gait(), 1000, 1.8, 8, said);
        check(said.isEmpty(), "a few steps across a room");
        walk(new HaleyContextWatch.Gait(), 1000, 0.5, 60, said);
        check(said.isEmpty(), "shuffling");

        check(!HaleyContextWatch.moved(null, true, 2_000), "already there when the watch begins");
        check(HaleyContextWatch.moved(null, true, 3_600_000), "arrived an hour later");
        check(HaleyContextWatch.moved(null, false, 2_000), "left");
        check(!HaleyContextWatch.moved(true, true, 3_600_000), "still there after a restart");
        check(HaleyContextWatch.moved(false, true, 2_000), "was away, now there");
        check(HaleyContextWatch.moved(true, false, 3_600_000), "was there, now away");
        HaleyContextWatch.Level l = new HaleyContextWatch.Level("a", "battery_c", true, 40, 5_000);
        l.see(45, 0);
        check(l.state.settle(6_000) == null, "already over when the watch begins");
        l.see(39, 10_000);
        check(l.state.settle(10_000) == null && l.state.value, "just under is not clear of it");
        l.see(37, 20_000);
        check(Boolean.FALSE.equals(l.state.settle(20_000)), "clear of it");
        l.see(41, 30_000);
        check(l.state.settle(32_000) == null, "not held long enough");
        l.see(Double.NaN, 33_000);
        check(Boolean.TRUE.equals(l.state.settle(35_500)), "held, and no reading changes nothing");
        l = new HaleyContextWatch.Level("b", "battery_pct", false, 20, 0);
        l.known(false);
        l.see(15, 0);
        check(Boolean.TRUE.equals(l.state.settle(0)), "passed while Haley was closed");
        l = new HaleyContextWatch.Level("c", "battery_pct", false, 20, 0);
        l.known(true);
        l.see(15, 0);
        check(l.state.settle(0) == null, "told before Haley was closed");
        var fence = new HaleySensorResetFence(1);
        var gated = new HaleyContextWatch.Level("charge", "battery_pct", true, 80, 0);
        gated.gateKey = "charging";
        gated.known(false);
        gated.observe(90, 10, fence::accepts);
        check(!gated.hasCurrentReading(fence::accepts), "no charge alert before gate is known");
        gated.seeGate(true, 20);
        gated.observe(90, 20, fence::accepts);
        check(gated.hasCurrentReading(fence::accepts), "paired charging and percentage accepted");
        gated.seeGate(false, 30);
        check(!gated.hasCurrentReading(fence::accepts), "unplugging cancels pending charge alert");
        gated.seeGate(true, 25);
        gated.observe(91, 25, fence::accepts);
        check(!gated.hasCurrentReading(fence::accepts), "late callback cannot reopen charging");
        gated.seeGate(true, 40);
        gated.observe(91, 40, fence::accepts);
        check(Boolean.TRUE.equals(gated.state.settle(1)), "fresh paired crossing fires");
        fence.reset("charging", 45);
        check(!gated.hasCurrentReading(fence::accepts), "gate reset cancels held readings");
        HaleyContextWatch.Level light = new HaleyContextWatch.Level("light", "light", true, 100, 5000);
        HaleyContextWatch.Level pressure = new HaleyContextWatch.Level("pressure", "pressure", true, 100, 5000);
        light.observe(50, 1000L * 1_000_000L, fence::accepts);
        pressure.observe(50, 1000L * 1_000_000L, fence::accepts);
        light.state.settle(6000);
        pressure.state.settle(6000);
        light.observe(200, 7000L * 1_000_000L, fence::accepts);
        pressure.observe(200, 7000L * 1_000_000L, fence::accepts);
        fence.reset("light", 8000L * 1_000_000L);
        check(!light.hasCurrentReading(fence::accepts) && light.state.settle(13000) == null,
                "a held pre-reset reading cannot fire");
        light.observe(200, 7500L * 1_000_000L, fence::accepts);
        check(!light.hasCurrentReading(fence::accepts), "a delayed old event cannot become fresh");
        check(pressure.hasCurrentReading(fence::accepts) && Boolean.TRUE.equals(pressure.state.settle(13000)),
                "rotating one sensor leaves another sensor's alert intact");
        light.observe(200, 14000L * 1_000_000L, fence::accepts);
        check(light.state.settle(19000) == null, "the first fresh reading after reset is a baseline");
        light.observe(50, 20000L * 1_000_000L, fence::accepts);
        check(Boolean.FALSE.equals(light.state.settle(25000)), "the new session can see the level fall");
        light.observe(200, 26000L * 1_000_000L, fence::accepts);
        check(Boolean.TRUE.equals(light.state.settle(32000)), "a new threshold crossing is still noticed");
        var powerFence = new HaleySensorResetFence(1);
        HaleyContextWatch.Level charging = new HaleyContextWatch.Level("power", "battery_pct", true, 70, 5000);
        charging.gateKey = "charging";
        charging.known(false);
        long ms = 1_000_000;
        charging.observe(90, 1000 * ms, powerFence::accepts);
        check(!charging.hasCurrentReading(powerFence::accepts) && charging.state.settle(7000) == null,
                "percentage alone cannot establish charging or start a hold");
        charging.seeGate(true, 8000 * ms);
        charging.observe(90, 8000 * ms, powerFence::accepts);
        check(charging.hasCurrentReading(powerFence::accepts), "one paired power sample is accepted");
        charging.seeGate(false, 9000 * ms);
        charging.seeGate(true, 8500 * ms);
        charging.observe(91, 8500 * ms, powerFence::accepts);
        check(!charging.hasCurrentReading(powerFence::accepts) && charging.state.settle(14000) == null,
                "unknown/unplug cancels the hold; stale charge cannot reopen it");
        charging.seeGate(true, 15000 * ms);
        charging.observe(90, 15000 * ms, powerFence::accepts);
        charging.seeGate(true, 17000 * ms);
        check(!charging.hasCurrentReading(powerFence::accepts), "new charging status cannot present old percent");
        charging.observe(90, 17000 * ms, powerFence::accepts);
        check(charging.hasCurrentReading(powerFence::accepts) && Boolean.TRUE.equals(charging.state.settle(20000)),
                "fresh paired readings preserve a legitimate threshold hold");
        powerFence.reset("charging", 21000 * ms);
        charging.observe(95, 21010 * ms, powerFence::accepts);
        check(!charging.hasCurrentReading(powerFence::accepts), "charge reset invalidates the paired alert evidence");
        System.out.println(fails == 0 ? "PASS" : fails + " failed");
        if (fails > 0) System.exit(1);
    }
}
