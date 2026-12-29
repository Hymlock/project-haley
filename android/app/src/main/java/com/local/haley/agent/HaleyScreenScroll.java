package com.local.haley.agent;

import android.app.KeyguardManager;
import android.content.Context;
import android.graphics.Path;
import android.graphics.Rect;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.view.accessibility.AccessibilityNodeInfo;
import android.view.accessibility.AccessibilityNodeInfo.AccessibilityAction;
import android.view.accessibility.AccessibilityWindowInfo;

import com.privateagent.private_agent.AgentAccessibilityService;

import java.util.ArrayDeque;
import java.util.List;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.function.Consumer;

/**
 * Moves through the page in front, for her own screen and the wake card alike: one page up, down,
 * left or right, the next or previous page, or all the way to the top or the end. The app's own
 * scroll action is used (Android 8 and up); a page that describes none is dragged up or down with one
 * finger. It is never dragged sideways: in a list that can delete or archive a row.
 */
public final class HaleyScreenScroll {
    private static final int NODE_LIMIT = 2000, MOST_PAGES = 80;
    private static final long MOST_MS = 12_000;
    /** The latest order; an earlier one still on its way stops when it changes. */
    private static final AtomicInteger latest = new AtomicInteger();

    /** {@code done} gets moved, end, nothing, changed, stopped, locked, private, no_app or off, on the main thread. */
    public static void move(Context context, String way, int times, Consumer<String> done) {
        final int mine = latest.incrementAndGet();
        final Handler main = new Handler(Looper.getMainLooper());
        final Context app = context.getApplicationContext();
        if ("stop".equals(way)) { done.accept("stopped"); return; }
        new Thread(() -> {
            String said;
            try { said = run(app, way, Math.max(1, Math.min(times, 20)), mine); } catch (RuntimeException gone) { said = "changed"; }
            final String out = said;
            main.post(() -> done.accept(out));
        }, "haley-scroll").start();
    }

    private static String run(Context app, String way, int times, int mine) {
        boolean whole = way.equals("top") || way.equals("end");
        boolean back = way.equals("up") || way.equals("left") || way.equals("top") || way.equals("previous");
        String first = way.equals("left") || way.equals("right") ? way : back ? "up" : "down";
        long until = SystemClock.elapsedRealtime() + MOST_MS;
        int window = -1, moved = 0;
        String direction = null;
        boolean dragged = false; // by finger, where the page describes no scrolling
        int still = 0; // pulls of a web page that showed nothing new, one after the other
        for (int i = 0; i < (whole ? MOST_PAGES : times) && SystemClock.elapsedRealtime() < until; i++) {
            if (latest.get() != mine) return "stopped";
            HaleyCardCover.stillAside();
            KeyguardManager lock = app.getSystemService(KeyguardManager.class);
            if (lock == null || lock.isKeyguardLocked()) return "locked";
            AgentAccessibilityService screen = AgentAccessibilityService.Companion.getInstance();
            if (screen == null) return "off";
            if (screen.ownerOnlyScreen()) return "private";
            if (Build.VERSION.SDK_INT >= 33) screen.clearCache();
            AccessibilityNodeInfo root = front(app, screen);
            if (root == null) return moved > 0 ? "changed" : "no_app";
            if (window == -1) window = root.getWindowId();
            else if (window != root.getWindowId()) return "changed"; // another page came up by itself: left alone
            if (direction == null) {
                direction = first;
                // A book or a gallery only turns sideways: there "next page", "top" and "end" go that way.
                boolean upright = find(root, "up") != null || find(root, "down") != null;
                if (!upright && !way.equals(first) && (find(root, "left") != null || find(root, "right") != null)) direction = back ? "left" : "right";
            }
            boolean upOrDown = direction.equals("up") || direction.equals("down");
            if (upOrDown && web(root) && clear()) {
                // A browser went on telling where the page was before the first move: its own scroll
                // then goes to the same place again, and "the top" was said in the middle of a page
                // (Chrome 113, emulator, Dec 13). A finger moves it from where it really is.
                Integer before = screen.screenMark();
                if (!pull(screen, root, direction, whole ? 150 : 380)) return moved > 0 ? "moved" : "nothing";
                moved++;
                SystemClock.sleep(whole ? 200 : 350);
                Integer after = screen.screenMark();
                still = before != null && before.equals(after) ? still + 1 : 0;
                if (still >= (whole ? 3 : 1)) return "end";
                continue;
            }
            Found found = find(root, direction);
            if (found == null && moved > 0) { // it may still be gliding
                SystemClock.sleep(350);
                found = find(root, direction);
            }
            boolean went;
            if (found != null) went = found.node.refresh() && found.node.isVisibleToUser() && found.node.performAction(found.with.getId());
            else if (moved == 0 && find(root, opposite(direction)) != null) return "end"; // it can only go the other way
            else if (moved > 0 && !dragged) return "end";
            else if (upOrDown) { dragged = true; went = drag(screen, root, direction); }
            else return moved > 0 ? "end" : "nothing";
            if (!went) return moved > 0 ? whole ? "end" : "moved" : found == null ? "nothing" : "end";
            moved++;
            SystemClock.sleep(whole ? 120 : 400);
        }
        return "moved";
    }

    private record Found(AccessibilityNodeInfo node, AccessibilityAction with) {}

    /** The app on top, not looking behind one that cannot be read. Her own app counts; her working glow does not. */
    private static AccessibilityNodeInfo front(Context app, AgentAccessibilityService screen) {
        boolean glow = HaleyAnswerActivity.shown();
        List<AccessibilityWindowInfo> windows = screen.getWindows();
        if (windows == null) return null;
        for (AccessibilityWindowInfo window : windows) {
            if (window.getType() != AccessibilityWindowInfo.TYPE_APPLICATION) continue;
            AccessibilityNodeInfo root = window.getRoot();
            if (root == null || root.getPackageName() == null) return null;
            if (glow && app.getPackageName().contentEquals(root.getPackageName())) { glow = false; continue; }
            return root;
        }
        return null;
    }

    private static String opposite(String direction) {
        return switch (direction) { case "up" -> "down"; case "down" -> "up"; case "left" -> "right"; default -> "left"; };
    }

    /** With more than one area that can go that way, the biggest is the page the owner means. */
    private static Found find(AccessibilityNodeInfo root, String direction) {
        AccessibilityAction action = switch (direction) {
            case "up" -> AccessibilityAction.ACTION_SCROLL_UP;
            case "down" -> AccessibilityAction.ACTION_SCROLL_DOWN;
            case "left" -> AccessibilityAction.ACTION_SCROLL_LEFT;
            default -> AccessibilityAction.ACTION_SCROLL_RIGHT;
        };
        boolean sideways = direction.equals("left") || direction.equals("right");
        // Most lists only say "forward" and "backward"; which way that goes shows in their shape.
        AccessibilityAction plain = direction.equals("down") || direction.equals("right")
                ? AccessibilityAction.ACTION_SCROLL_FORWARD : AccessibilityAction.ACTION_SCROLL_BACKWARD;
        var nodes = new ArrayDeque<AccessibilityNodeInfo>();
        nodes.add(root);
        Found found = null;
        long size = 0;
        for (int examined = 0; !nodes.isEmpty() && examined < NODE_LIMIT; examined++) {
            var node = nodes.removeFirst();
            if (!node.isVisibleToUser() || node.isPassword()) continue;
            if (node.isEnabled() && node.isScrollable()) {
                var can = node.getActionList();
                var at = new Rect();
                node.getBoundsInScreen(at);
                var use = can.contains(action) ? action
                        : can.contains(plain) && !says(can) && sideways == sideways(node, at) ? plain : null;
                long area = (long) at.width() * at.height();
                if (use != null && area > size) { found = new Found(node, use); size = area; }
            }
            for (int i = 0, n = node.getChildCount(); i < n; i++) {
                var child = node.getChild(i);
                if (child != null) nodes.add(child);
            }
        }
        return found;
    }

    /** One finger up or down the middle of the window; true only when the page looks different after it. */
    private static boolean drag(AgentAccessibilityService screen, AccessibilityNodeInfo root, String direction) {
        Integer before = screen.screenMark();
        if (!pull(screen, root, direction, 380)) return false;
        SystemClock.sleep(250);
        Integer after = screen.screenMark();
        return before == null || !before.equals(after);
    }

    /** Most of the window is a web page. */
    private static boolean web(AccessibilityNodeInfo root) {
        Rect all = new Rect(), at = new Rect();
        root.getBoundsInScreen(all);
        var nodes = new ArrayDeque<AccessibilityNodeInfo>();
        nodes.add(root);
        for (int examined = 0; !nodes.isEmpty() && examined < 300; examined++) {
            var node = nodes.removeFirst();
            if (!node.isVisibleToUser()) continue;
            if ("android.webkit.WebView".contentEquals(String.valueOf(node.getClassName()))) {
                node.getBoundsInScreen(at);
                if ((long) at.width() * at.height() * 2 > (long) all.width() * all.height()) return true;
                continue;
            }
            for (int i = 0, n = node.getChildCount(); i < n; i++) {
                var child = node.getChild(i);
                if (child != null) nodes.add(child);
            }
        }
        return false;
    }

    /**
     * Android (12 and up) lets no finger through a screen of another app, even a see-through one
     * that takes no touches: her working glow ate every pull. It goes first, unless it holds a
     * model or a job that would be lost with it.
     */
    private static boolean clear() {
        if (!HaleyAnswerActivity.shown()) return true;
        if (LocalChat.modelBusy() || HaleyHeadless.longJobRunning()) return false;
        HaleyAnswerActivity.drop();
        for (int i = 0; i < 20 && HaleyAnswerActivity.shown(); i++) SystemClock.sleep(50);
        SystemClock.sleep(200); // the window itself goes a moment after
        return !HaleyAnswerActivity.shown();
    }

    /** One finger up or down the middle of the window, in so many milliseconds; true when Android did it. */
    private static boolean pull(AgentAccessibilityService screen, AccessibilityNodeInfo root, String direction, long ms) {
        Rect at = new Rect();
        root.getBoundsInScreen(at);
        if (at.height() < 200 || !clear()) return false;
        float x = at.exactCenterX(), low = at.top + at.height() * 0.75f, high = at.top + at.height() * 0.3f;
        Path path = new Path();
        path.moveTo(x, direction.equals("down") ? low : high);
        // A finger that starts downward at the top of a page reloads it, and a half-filled form was
        // gone (Chrome, emulator, Dec 13). One that goes the other way first only ever scrolls.
        if (direction.equals("up")) {
            path.lineTo(x, at.top + at.height() * 0.2f);
            ms = Math.max(ms, 300);
        }
        path.lineTo(x, direction.equals("down") ? high : low);
        var over = new CountDownLatch(1);
        boolean[] went = {false};
        boolean taken = screen.dispatchGesture(new android.accessibilityservice.GestureDescription.Builder()
                .addStroke(new android.accessibilityservice.GestureDescription.StrokeDescription(path, 0, ms)).build(),
                new android.accessibilityservice.AccessibilityService.GestureResultCallback() {
                    @Override public void onCompleted(android.accessibilityservice.GestureDescription g) { went[0] = true; over.countDown(); }
                    @Override public void onCancelled(android.accessibilityservice.GestureDescription g) { over.countDown(); }
                }, new Handler(Looper.getMainLooper()));
        if (!taken) return false;
        try { if (!over.await(2, TimeUnit.SECONDS)) return false; } catch (InterruptedException stop) { return false; }
        return went[0];
    }

    /** It names its directions itself, so "forward" is not a guess to make for it. */
    private static boolean says(List<AccessibilityAction> can) {
        return can.contains(AccessibilityAction.ACTION_SCROLL_UP) || can.contains(AccessibilityAction.ACTION_SCROLL_DOWN)
                || can.contains(AccessibilityAction.ACTION_SCROLL_LEFT) || can.contains(AccessibilityAction.ACTION_SCROLL_RIGHT);
    }

    /** A pager, a one-row list, or a strip much wider than it is tall. */
    private static boolean sideways(AccessibilityNodeInfo node, Rect at) {
        String kind = String.valueOf(node.getClassName());
        if (kind.contains("Horizontal") || kind.contains("ViewPager")) return true;
        var rows = node.getCollectionInfo();
        if (rows != null && rows.getRowCount() == 1 && rows.getColumnCount() > 1) return true;
        return at.width() > 3L * at.height();
    }

    private HaleyScreenScroll() {}
}
