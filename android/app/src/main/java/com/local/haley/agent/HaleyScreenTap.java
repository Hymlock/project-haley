package com.local.haley.agent;

import android.content.Context;
import android.graphics.Rect;
import android.os.Build;
import android.os.SystemClock;
import android.view.accessibility.AccessibilityNodeInfo;
import android.view.accessibility.AccessibilityWindowInfo;
import com.privateagent.private_agent.AgentAccessibilityService;

import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.List;

/** Presses one thing the owner named in the app under the card, by its own click action, never a blind spot. */
final class HaleyScreenTap {
    private static final int NODE_LIMIT = 2500;

    private record Spot(AccessibilityNodeInfo press, String label, Rect at, int fit) {}

    private static String asked = "";
    private static long askedAt = -60_000;
    /** A press waiting for the owner's lock, and the one it was just given for. */
    private static String paying = "", paid = "";
    private static long paidAt = -60_000;
    private static String payingWhat;

    /** What the owner's lock is to be asked for, once, when {@link #once} stopped at a button that may spend money. */
    static String toCheck() { String what = payingWhat; payingWhat = null; return what; }
    /** It was the owner: that one press, in that one app, may go through now. */
    static void checked() { paid = paying; paidAt = SystemClock.elapsedRealtime(); }

    private static HaleyScreenTapWords.Ask choice;
    private static long choiceAt = -60_000;
    private static List<String> choices = List.of();

    /** The answer to "Which one?": "the second one", or its name. Null when the words are about something else. */
    static HaleyScreenTapWords.Ask pick(String said) {
        HaleyScreenTapWords.Ask open = choice;
        choice = null;
        if (open == null || SystemClock.elapsedRealtime() - choiceAt > 30_000) return null;
        return HaleyScreenTapWords.pick(said, open, choices);
    }


    /** Asks which one, and keeps what there was for the answer and for the buttons on the card. */
    private static String which(HaleyScreenTapWords.Ask ask, List<Spot> spots) {
        choice = ask;
        choiceAt = SystemClock.elapsedRealtime();
        List<String> names = new ArrayList<>();
        for (Spot s : spots.subList(0, Math.min(6, spots.size())))
            names.add(s.label().length() > 40 ? s.label().substring(0, 40) + "…" : s.label());
        boolean apart = names.stream().distinct().count() == names.size();
        if (!apart) for (int i = 0; i < names.size(); i++) names.set(i, (i + 1) + ". " + names.get(i));
        choices = names;
        return apart && spots.size() <= 4
                ? "Which one: " + String.join(", ", names.subList(0, names.size() - 1)) + (names.size() > 1 ? " or " : "") + names.get(names.size() - 1) + "?"
                : "There are " + spots.size() + " of those here. Which one?";
    }

    /** The choices of an open "Which one?", for the buttons; empty when nothing was asked. */
    static List<String> choices() {
        return choice == null || SystemClock.elapsedRealtime() - choiceAt > 30_000 ? List.of() : choices;
    }

    /** What to say, or null when nothing on the screen fits. Runs while the app can be seen ({@link HaleyScreenVision#seen}). */
    static String once(Context context, HaleyScreenTapWords.Ask ask) {
        if (Build.VERSION.SDK_INT < 30) return "Tapping from the wake card needs Android 11 or newer.";
        AgentAccessibilityService screen = AgentAccessibilityService.Companion.getInstance();
        if (screen == null) return "Turn on Haley Screen Control in Permissions to tap by voice.";
        var current = HaleyScreenVision.frontTarget(context, screen);
        if (current == null) return hidden(screen);
        String app = current.id().app();
        if (androids(app) && !(app.contains("permissioncontroller") && AgentAccessibilityService.Companion.mayAnswer(context))) return AgentAccessibilityService.OWN_TAP;
        try {
            List<Spot> spots = find(current.root(), ask);
            // On the home screen every label is an app: "hit play" is not the Play Store.
            if (!ask.within() && screen.homePackages().contains(app)) spots.removeIf(s -> HaleyScreenTapWords.fits(s.label(), ask) < 3);
            if (spots.isEmpty()) return null;
            if (ask.which() == 0 && spots.size() > 1) {
                return which(ask, spots);
            }
            choice = null;
            int index = ask.which() == -1 ? spots.size() - 1 : Math.max(0, ask.which() - 1);
            if (index >= spots.size()) return "I only see " + spots.size() + " of those here.";
            Spot spot = spots.get(index);
            String name = spot.label().length() > 60 ? spot.label().substring(0, 60) + "…" : spot.label();
            if (HaleyScreenTapWords.spends(spot.label()) && !screen.homePackages().contains(app)
                    && HaleyScreenTapWords.spends(spot.label(), all(current.root()))) {
                String key = app + "|" + spot.label();
                if (HaleyOwnerCheck.twice(context)) {
                    boolean again = key.equals(asked) && SystemClock.elapsedRealtime() - askedAt < 30_000;
                    asked = again ? "" : key;
                    askedAt = SystemClock.elapsedRealtime();
                    if (!again) return "\"" + name + "\" may spend money. Say it once more and I'll tap it.";
                } else {
                    boolean owner = key.equals(paid) && SystemClock.elapsedRealtime() - paidAt < 10_000;
                    paid = "";
                    if (!owner) {
                        paying = key;
                        payingWhat = "Tap \"" + name + "\"";
                        return "";
                    }
                }
            }
            String blocked = HaleyScreenVision.guard(context, screen, current.id());
            if (blocked != null) return blocked;
            if (!spot.press().refresh() || !spot.press().isEnabled()) return "That changed just now. Ask again.";
            if (spot.press().isEditable()) spot.press().performAction(AccessibilityNodeInfo.ACTION_FOCUS);
            return spot.press().performAction(AccessibilityNodeInfo.ACTION_CLICK) ? "Tapped " + name + "." : "The app did not take that tap.";
        } catch (RuntimeException gone) {
            return "I couldn't tap that.";
        }
    }

    /**
     * Android's own permission box shows nothing to an app that is not declared an accessibility tool
     * (AccessibilityServiceInfo.isAccessibilityTool): the window is there, has no content and does not say whose it is.
     */
    private static String hidden(AgentAccessibilityService screen) {
        for (var window : screen.getWindows()) {
            if (window.getType() != AccessibilityWindowInfo.TYPE_APPLICATION) continue;
            return window.getRoot() != null ? null : AgentAccessibilityService.UNREADABLE;
        }
        return null;
    }

    static boolean androids(String app) {
        return app.contains("permissioncontroller") || app.contains("packageinstaller");
    }

    private static List<Spot> find(AccessibilityNodeInfo root, HaleyScreenTapWords.Ask ask) {
        Rect page = new Rect();
        root.getBoundsInScreen(page);
        List<Spot> found = new ArrayList<>();
        var nodes = new ArrayDeque<AccessibilityNodeInfo>();
        nodes.add(root);
        for (int seen = 0; !nodes.isEmpty() && seen < NODE_LIMIT; seen++) {
            var node = nodes.removeFirst();
            if (!node.isVisibleToUser()) continue;
            for (int i = 0, n = node.getChildCount(); i < n; i++) {
                var child = node.getChild(i);
                if (child != null) nodes.add(child);
            }
            int fit;
            String label;
            if (ask.name().isEmpty()) {
                if (!pressable(node) || !is(node, ask.kind(), page)) continue;
                label = words(node);
                fit = 3;
            } else {
                label = own(node);
                fit = HaleyScreenTapWords.fits(label, ask);
                if (fit == 0) continue;
            }
            if (label.isEmpty() && !ask.kind().matches("box|photo")) continue;
            var press = node;
            while (press != null && !pressable(press)) press = press.getParent();
            if (press == null || !press.isEnabled() || press.isPassword()) continue;
            // A named link, button or box is that kind of thing; other kinds are only how it is called.
            if (!ask.name().isEmpty() && (ask.kind().equals("link") || ask.kind().equals("box")) && is(press, ask.kind(), page)) fit += 3;
            Rect at = new Rect();
            press.getBoundsInScreen(at);
            found.add(new Spot(press, label.isEmpty() ? ask.kind().equals("photo") ? "the photo" : "the box" : label, at, fit));
        }
        int best = found.stream().mapToInt(Spot::fit).max().orElse(0);
        List<Spot> out = new ArrayList<>();
        for (Spot s : found) {
            if (s.fit() < best) continue;
            // The words and the thing around them are one thing to press.
            if (out.stream().noneMatch(o -> o.press().equals(s.press()) || o.at().equals(s.at()))) out.add(s);
        }
        // "The second result" counts results: on a web page, those are the links that are headings.
        if (ask.name().isEmpty() && ask.kind().matches("item|photo")) {
            List<Spot> heads = new ArrayList<>();
            for (Spot spot : out) if (heading(spot.press())) heads.add(spot);
            out = heads.size() > 1 ? heads : inList(out);
        }
        // "The search box" on a web page is the page's, not the browser's own address bar.
        if (ask.kind().equals("box")) {
            List<Spot> inside = new ArrayList<>();
            for (Spot spot : out) if (inPage(spot.press())) inside.add(spot);
            if (!inside.isEmpty()) out = inside;
        }
        out.sort(Comparator.<Spot>comparingInt(s -> s.at().top).thenComparingInt(s -> s.at().left));
        return out;
    }

    private static boolean inPage(AccessibilityNodeInfo node) {
        for (var up = node.getParent(); up != null; up = up.getParent())
            if (String.valueOf(up.getClassName()).endsWith("WebView")) return true;
        return false;
    }

    /** With a list on the screen, its rows are what is counted, not the search box above them. */
    private static List<Spot> inList(List<Spot> all) {
        var lists = new java.util.LinkedHashMap<AccessibilityNodeInfo, List<Spot>>();
        for (Spot s : all) {
            for (var up = s.press().getParent(); up != null; up = up.getParent()) {
                if (up.getCollectionInfo() == null && !String.valueOf(up.getClassName()).matches(".*(?:RecyclerView|ListView|GridView)")) continue;
                lists.computeIfAbsent(up, k -> new ArrayList<>()).add(s);
                break;
            }
        }
        return lists.values().stream().filter(l -> l.size() > 1).max(Comparator.comparingInt(List::size)).orElse(all);
    }

    private static boolean listed(AccessibilityNodeInfo node) {
        for (var up = node.getParent(); up != null; up = up.getParent())
            if (up.getCollectionInfo() != null || String.valueOf(up.getClassName()).matches(".*(?:RecyclerView|ListView|GridView)")) return true;
        return false;
    }

    private static boolean pressable(AccessibilityNodeInfo node) {
        return node.isClickable() || node.isEditable();
    }

    static boolean is(AccessibilityNodeInfo node, String kind, Rect page) {
        String type = String.valueOf(node.getClassName());
        return switch (kind) {
            case "link" -> String.valueOf(node.getExtras().get("AccessibilityNodeInfo.chromeRole")).equals("link")
                    || String.valueOf(node.getExtras().get("AccessibilityNodeInfo.roleDescription")).equalsIgnoreCase("link");
            case "button" -> type.endsWith("Button");
            case "box" -> node.isEditable();
            case "photo" -> {
                Rect at = new Rect();
                node.getBoundsInScreen(at);
                // A tile in a grid or list, whether or not the app gave it a name.
                yield !node.isEditable() && !type.endsWith("Button") && at.width() * 7 >= page.width() && at.height() * 7 >= page.width()
                        && at.height() * 2 < page.height() && listed(node);
            }
            case "item" -> {
                Rect at = new Rect();
                node.getBoundsInScreen(at);
                // A row or a tile, not a toolbar button and not the page itself.
                yield !node.isEditable() && at.width() * 3 >= page.width() && at.height() * 2 < page.height() || heading(node);
            }
            default -> true;
        };
    }

    private static boolean heading(AccessibilityNodeInfo node) {
        if (node.isHeading()) return true;
        var up = node.getParent();
        if (up != null && up.isHeading()) return true;
        for (int i = 0, n = Math.min(node.getChildCount(), 6); i < n; i++) {
            var child = node.getChild(i);
            if (child != null && child.isHeading()) return true;
        }
        return false;
    }

    static String own(AccessibilityNodeInfo node) {
        if (node.isPassword()) return "";
        CharSequence said = node.getContentDescription();
        if (said == null || said.length() == 0) said = node.isEditable() && node.getHintText() != null ? node.getHintText() : node.getText();
        return said == null ? "" : said.toString().trim().replaceAll("\\s+", " ");
    }

    /** Every word in sight, to see whether a price is. */
    private static String all(AccessibilityNodeInfo root) {
        var out = new StringBuilder();
        var nodes = new ArrayDeque<AccessibilityNodeInfo>();
        nodes.add(root);
        for (int seen = 0; !nodes.isEmpty() && seen < NODE_LIMIT; seen++) {
            var at = nodes.removeFirst();
            if (!at.isVisibleToUser()) continue;
            out.append(own(at)).append(' ');
            if (at.getText() != null && !at.isPassword()) out.append(at.getText()).append(' ');
            for (int i = 0, n = at.getChildCount(); i < n; i++) {
                var child = at.getChild(i);
                if (child != null) nodes.add(child);
            }
        }
        return out.toString();
    }

    /** Its own words, or the first words inside it. */
    static String words(AccessibilityNodeInfo node) {
        var nodes = new ArrayDeque<AccessibilityNodeInfo>();
        nodes.add(node);
        for (int seen = 0; !nodes.isEmpty() && seen < 40; seen++) {
            var at = nodes.removeFirst();
            String said = own(at);
            if (!said.isEmpty()) return said;
            for (int i = 0, n = at.getChildCount(); i < n; i++) {
                var child = at.getChild(i);
                if (child != null) nodes.add(child);
            }
        }
        return "";
    }

    private HaleyScreenTap() {}
}
