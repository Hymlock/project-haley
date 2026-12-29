package com.local.haley.agent;

import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

/** Plain-Java checks for HaleyQueuePanel (run by tool/verify_queue_panel.ps1). */
public final class HaleyQueuePanelTest {
    private HaleyQueuePanelTest() { }

    private static Map<String, Object> run(boolean shown, boolean over) {
        Map<String, Object> m = new HashMap<>();
        m.put("kind", "run");
        m.put("shown", shown);
        m.put("over", over);
        return m;
    }

    private static void check(boolean ok, String what) {
        if (!ok) throw new AssertionError(what);
    }

    public static void main(String[] args) {
        List<Map<String, Object>> runs = new ArrayList<>();
        check(HaleyQueuePanel.namesQueue("what is in the queue"), "spoken queue question");
        check(HaleyQueuePanel.namesQueue("whats currently in my queue"), "normalized contraction");
        check(HaleyQueuePanel.namesQueue("open the queue card"), "explicit open");
        check(!HaleyQueuePanel.namesQueue("show my list"), "generic list is not a queue");
        check(!HaleyQueuePanel.namesQueue("cancel the queue"), "not a destructive alias");
        check(!HaleyQueuePanel.live(runs), "no runs: nothing live");
        check(!HaleyQueuePanel.live(null), "no list: nothing live");
        runs.add(run(true, true));
        check(!HaleyQueuePanel.live(runs), "a finished card does not hold the panel");
        runs.add(run(false, false));
        check(!HaleyQueuePanel.live(runs), "a run without a card yet does not hold it");
        runs.add(run(true, false));
        check(HaleyQueuePanel.live(runs), "a live queue holds the panel");
        System.out.println("PASS: HaleyQueuePanel");
    }
}