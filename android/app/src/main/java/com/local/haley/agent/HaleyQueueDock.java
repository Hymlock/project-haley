package com.local.haley.agent;

import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;

/**
 * The wake dock's View queue button can be put away (#1005 item 3). A swipe puts it away, and so
 * does closing the queue card with its own X. Progress on the runs it showed then never brings it
 * back. New eligible work does: a run that earned the card and was not in the queue when it was
 * put away. Asking for the queue ("show the queue") also brings it back. The button's own tap
 * that closes the card (item 2) does not put it away.
 *
 * Plain Java over the run news HaleyHeadless.runs() holds, so it is tested on the PC. There is one
 * dock for the process, so a new wake session does not bring back a button put away on the same queue.
 */
final class HaleyQueueDock {
    static final HaleyQueueDock HOME = new HaleyQueueDock();

    /** The ids of the runs on the queue when the button was put away; null while it is not. */
    private Set<Long> away;

    static long id(Map<String, Object> news) {
        Object run = news == null ? null : news.get("run");
        Object id = run instanceof Map<?, ?> r ? r.get("id") : null;
        return id instanceof Number n ? n.longValue() : 0L;
    }

    /** Whether the button shows for this queue (what the queue card would list). */
    synchronized boolean shows(List<Map<String, Object>> queue) {
        if (queue == null || queue.isEmpty()) return false;
        if (away == null) return true;
        for (Map<String, Object> run : queue) {
            if (!away.contains(id(run))) {
                away = null; // new work: the button is back for the whole queue
                return true;
            }
        }
        return false;
    }

    /** The owner swiped the button away, or closed the queue card with its X. */
    synchronized void putAway(List<Map<String, Object>> queue) {
        Set<Long> ids = new HashSet<>();
        if (queue != null) for (Map<String, Object> run : queue) ids.add(id(run));
        away = ids;
    }

    /** The queue card closed. Its own X puts the button away; the button's own toggle does not. */
    void cardClosed(boolean byButton, List<Map<String, Object>> queue) {
        if (!byButton) putAway(queue);
    }

    /** The owner asked for the queue: the button is back. */
    synchronized void asked() {
        away = null;
    }

    synchronized boolean isAway() {
        return away != null;
    }

    /** A finger moving more sideways than up or down, past the touch slop, is a swipe. */
    static boolean sliding(float dx, float dy, float slop) {
        return Math.abs(dx) > slop && Math.abs(dx) > Math.abs(dy);
    }

    /** Let go past a third of the button's width: it goes. Short of that, it springs back. */
    static boolean gone(float dx, float width) {
        return width > 0 && Math.abs(dx) > width / 3f;
    }

    /** The button fades as it slides out. */
    static float fade(float dx, float width) {
        if (width <= 0) return 1f;
        return Math.max(0.2f, 1f - Math.abs(dx) / width);
    }
}