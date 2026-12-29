package com.local.haley.agent;

import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

/** Plain-Java checks for HaleyQueueDock (run by tool/verify_queue_dock.ps1). */
public final class HaleyQueueDockTest {
    private HaleyQueueDockTest() { }

    private static Map<String, Object> run(long id, int done, boolean over) {
        Map<String, Object> inner = new HashMap<>();
        inner.put("id", id);
        inner.put("done", done);
        Map<String, Object> news = new HashMap<>();
        news.put("kind", "run");
        news.put("shown", true);
        news.put("over", over);
        news.put("run", inner);
        return news;
    }

    private static void check(boolean ok, String what) {
        if (!ok) throw new AssertionError(what);
    }

    public static void main(String[] args) {
        HaleyQueueDock dock = new HaleyQueueDock();
        List<Map<String, Object>> queue = new ArrayList<>();
        check(!dock.shows(queue), "no queue: no button");
        queue.add(run(7, 0, false));
        check(dock.shows(queue), "a queue: the button shows");

        dock.putAway(queue);
        check(!dock.shows(queue), "swiped away: gone");
        queue.set(0, run(7, 1, false));
        check(!dock.shows(queue), "progress on the same run does not bring it back");
        queue.set(0, run(7, 1, true));
        check(!dock.shows(queue), "that run finishing does not bring it back");

        queue.add(run(9, 0, false));
        check(dock.shows(queue), "new eligible work brings it back");
        check(dock.shows(queue) && !dock.isAway(), "and it stays back");

        dock.cardClosed(true, queue);
        check(dock.shows(queue), "the button's own toggle closing the card keeps the button");
        dock.cardClosed(false, queue);
        check(!dock.shows(queue), "closing the last queue card with its X removes the button");
        dock.asked();
        check(dock.shows(queue), "asking for the queue brings it back");

        check(!HaleyQueueDock.sliding(4, 1, 8), "inside the slop is a tap");
        check(!HaleyQueueDock.sliding(20, 30, 8), "mostly up or down is not a swipe");
        check(HaleyQueueDock.sliding(-20, 5, 8), "sideways past the slop is a swipe");
        check(!HaleyQueueDock.gone(90, 300), "short of a third springs back");
        check(HaleyQueueDock.gone(-120, 300), "past a third goes, either way");
        check(!HaleyQueueDock.gone(120, 0), "a button not laid out never goes");
        check(HaleyQueueDock.fade(0, 300) == 1f && HaleyQueueDock.fade(600, 300) == 0.2f, "fade range");
        System.out.println("PASS: HaleyQueueDock");
    }
}