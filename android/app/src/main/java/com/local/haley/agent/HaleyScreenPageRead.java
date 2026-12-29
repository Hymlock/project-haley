package com.local.haley.agent;

import android.accessibilityservice.AccessibilityService;
import android.app.KeyguardManager;
import android.content.Context;
import android.graphics.Rect;
import android.os.Build;
import android.os.Handler;
import android.os.SystemClock;
import android.view.accessibility.AccessibilityNodeInfo;
import android.view.accessibility.AccessibilityNodeInfo.AccessibilityAction;
import com.privateagent.private_agent.AgentAccessibilityService;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.CompletableFuture;
import java.util.function.BooleanSupplier;
import java.util.function.Consumer;
import java.util.regex.Pattern;

/**
 * Read down one explicitly chosen current page without a web request, gesture, or click.
 * No continuation across an unverified window, an ambiguous scroll region, or unreadable text.
 */
public final class HaleyScreenPageRead {
    public record Result(String status, String words, boolean limited) { }
    private record Region(AccessibilityNodeInfo node, AccessibilityAction forward) { }
    private record View(Region region, List<String> lines, String address) { }
    private static final long MAX_MS = 9_000;
    private static final int VIEWPORTS = 12, NODE_LIMIT = 800;
    private static final Pattern ADDRESS = Pattern.compile(
            "(url_bar|location_bar|url_field|address_bar|toolbar_url|omnibar|url_text|mozac_browser_toolbar)",
            Pattern.CASE_INSENSITIVE);

    public static void collect(Context application, BooleanSupplier requested, Consumer<Result> done) {
        var lock = application.getSystemService(KeyguardManager.class);
        // Unlike a single snapshot, this will also move the page. Require a secure-window
        // probe before every viewport; old Android stays on the selected-screen route.
        if (Build.VERSION.SDK_INT < 34) { done.accept(new Result("unavailable", "", false)); return; }
        var screen = AgentAccessibilityService.Companion.getInstance();
        if (screen == null) { done.accept(new Result("unavailable", "", false)); return; }
        new Run(application, screen, lock, requested, done).start();
    }

    private static final class Run {
        final Context app;
        final AgentAccessibilityService screen;
        final KeyguardManager lock;
        final BooleanSupplier requested;
        final Consumer<Result> reply;
        final Handler main;
        final HaleyPageReadBuffer words = new HaleyPageReadBuffer();
        final long until = SystemClock.elapsedRealtime() + MAX_MS;
        HaleyScreenVision.Window window;
        AccessibilityNodeInfo original;
        String address;
        Runnable restore = () -> {};
        int viewports;
        boolean moved, done;
        private final Runnable timeout = () -> end("stopped", true);

        Run(Context app, AgentAccessibilityService screen, KeyguardManager lock,
            BooleanSupplier requested, Consumer<Result> reply) {
            this.app = app; this.screen = screen; this.lock = lock;
            this.requested = requested; this.reply = reply;
            main = new Handler(app.getMainLooper());
        }

        void start() {
            main.postDelayed(timeout, MAX_MS);
            HaleyCardCover.aside(true, () -> target() != null, back -> {
                if (done) { back.run(); return; }
                restore = back;
                viewport();
            });
        }

        HaleyScreenVision.Target target() {
            try {
                if (lock == null || lock.isDeviceLocked() || lock.isKeyguardLocked()
                        || screen != AgentAccessibilityService.Companion.getInstance()) return null;
                var t = HaleyScreenVision.frontTarget(app, screen, true);
                if (t == null || HaleyScreenTap.androids(t.id().app())) return null;
                return window == null || window.equals(t.id()) ? t : null;
            } catch (RuntimeException gone) { return null; }
        }

        void viewport() {
            if (done) return;
            if (!requested.getAsBoolean()) { end("stopped", true); return; }
            var current = target();
            if (current == null) { end("changed", true); return; }
            HaleyCardCover.stillAside();
            if (window == null) window = current.id();
            try {
                screen.takeScreenshotOfWindow(window.id(), app.getMainExecutor(),
                        new AccessibilityService.TakeScreenshotCallback() {
                    @Override public void onFailure(int error) {
                        end(error == AccessibilityService.ERROR_TAKE_SCREENSHOT_SECURE_WINDOW ? "secure" : "changed", true);
                    }
                    @Override public void onSuccess(AccessibilityService.ScreenshotResult shot) {
                        shot.getHardwareBuffer().close();
                        if (done) return;
                        if (!requested.getAsBoolean()) { end("stopped", true); return; }
                        CompletableFuture.supplyAsync(() -> {
                            screen.clearCache();
                            var same = target();
                            return same == null || screen.ownerOnlyScreen() ? null : view(same.root());
                        }).whenCompleteAsync((present, error) -> reviewed(present), app.getMainExecutor());
                    }
                });
            } catch (RuntimeException gone) { end("changed", true); }
        }

        void reviewed(View present) {
            if (done) return;
            if (!requested.getAsBoolean()) { end("stopped", true); return; }
            if (target() == null) { end("changed", true); return; }
            if (present == null) { end("changed", true); return; }
            if (present.region == null || present.lines.isEmpty()) {
                end(moved ? "changed" : "unavailable", true);
                return;
            }
            var region = present.region;
            if (original == null) {
                original = region.node;
                address = present.address;
            } else if (!original.equals(region.node) || !address.equals(present.address)) {
                end("changed", true);
                return;
            }
            switch (words.append(present.lines)) {
                case NO_OVERLAP, LIMIT, SAME -> { end("ok", true); return; }
                default -> { }
            }
            viewports++;
            if (region.forward == null) { end("ok", false); return; }
            if (viewports >= VIEWPORTS || SystemClock.elapsedRealtime() + 400 >= until) {
                end("ok", true); return;
            }
            try {
                // Main-thread action, using exactly the inspected node. A new owner
                // command or window wins before dispatch; no unscoped gesture fallback.
                if (!requested.getAsBoolean()) { end("stopped", true); return; }
                if (target() == null || !region.node.refresh() || !region.node.isVisibleToUser()
                        || !region.node.getActionList().contains(region.forward)) {
                    end("changed", true); return;
                }
                if (!region.node.performAction(region.forward.getId())) {
                    end("ok", true); return;
                }
                moved = true;
                main.postDelayed(this::viewport, 350);
            } catch (RuntimeException gone) { end("changed", true); }
        }

        void end(String status, boolean limited) {
            if (done) return;
            done = true;
            main.removeCallbacks(timeout);
            try {
                boolean valid = status.equals("ok") && requested.getAsBoolean() && target() != null;
                reply.accept(new Result(valid ? "ok" : status.equals("ok") ? "stopped" : status,
                        valid ? words.words() : "", limited));
            } finally { restore.run(); }
        }
    }

    /** Exactly one wide WebView/ScrollView. Lists, carousels, pagers and form fields
     * are not a continuous page, and credentials are never collected. */
    private static View view(AccessibilityNodeInfo root) {
        var nodes = new ArrayDeque<AccessibilityNodeInfo>();
        Rect screen = new Rect();
        root.getBoundsInScreen(screen);
        nodes.add(root);
        Region region = null;
        String address = "";
        int seen = 0;
        while (!nodes.isEmpty()) {
            if (++seen > NODE_LIMIT) return null;
            var n = nodes.removeFirst();
            if (!n.isVisibleToUser()) continue;
            if (n.isPassword()) return null;
            String id = n.getViewIdResourceName();
            if (id != null && n.getText() != null && ADDRESS.matcher(id).find()) {
                if (!address.isEmpty()) return null;
                address = n.getText().toString();
            }
            String type = String.valueOf(n.getClassName());
            if (n.isEnabled() && !n.isEditable() && (type.equals("android.webkit.WebView")
                    || type.equals("android.widget.ScrollView") || type.endsWith(".NestedScrollView"))) {
                Rect bounds = new Rect();
                n.getBoundsInScreen(bounds);
                if (bounds.intersect(screen) && screen.height() > 0 && screen.width() > 0
                        && bounds.width() * 5L >= screen.width() * 4L && bounds.height() * 2L >= screen.height()) {
                    if (region != null) return new View(null, List.of(), "");
                    var actions = n.getActionList();
                    var down = actions.contains(AccessibilityAction.ACTION_SCROLL_DOWN)
                            ? AccessibilityAction.ACTION_SCROLL_DOWN
                            : actions.contains(AccessibilityAction.ACTION_SCROLL_FORWARD)
                              && !actions.contains(AccessibilityAction.ACTION_SCROLL_LEFT)
                              && !actions.contains(AccessibilityAction.ACTION_SCROLL_RIGHT)
                            ? AccessibilityAction.ACTION_SCROLL_FORWARD : null;
                    region = new Region(n, down);
                }
            }
            for (int i = 0, childCount = n.getChildCount(); i < childCount; i++) {
                var child = n.getChild(i);
                if (child != null) nodes.addLast(child);
            }
        }
        if (region == null) return new View(null, List.of(), "");
        nodes.push(region.node);
        List<String> lines = new ArrayList<>();
        int chars = 0;
        while (!nodes.isEmpty()) {
            if (++seen > NODE_LIMIT * 2) return null;
            var n = nodes.pop();
            if (!n.isVisibleToUser()) continue;
            if (n.isPassword()) return null;
            if (!n.isEditable() && n.getText() != null) {
                String text = n.getText().toString();
                chars += text.length();
                if (chars > 48_000) return null;
                lines.addAll(List.of(text.split("\\R")));
            }
            for (int i = n.getChildCount()-1; i >= 0; i--) {
                var child = n.getChild(i);
                if (child != null) nodes.push(child);
            }
        }
        return new View(region, lines, address);
    }

    private HaleyScreenPageRead() {}
}
