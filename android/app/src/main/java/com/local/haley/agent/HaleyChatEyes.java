package com.local.haley.agent;

import java.text.Normalizer;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.regex.Pattern;

/**
 * What is what on a chat app's screen, for a new message Haley types and sends there
 * (HaleyChatHands.kt does the touching): the search, the rows for a name, the name at the top of
 * an open chat, the message box, its Send button, and whether the words arrived. It knows no app:
 * it goes by labels, roles and where things stand, and answers "nothing" when it is not sure.
 * Plain Java: tested on the host (tool/HaleyChatEyesTest.java).
 */
public final class HaleyChatEyes {
    private HaleyChatEyes() {}

    /** One control or text; [parent] is its index in the same list, always lower than its own. */
    public static final class Node {
        public int parent = -1, left, top, right, bottom;
        public String text = "", about = "", hint = "", id = "";
        public boolean click, edit, hinting, scrolls;

        int middle() { return (top + bottom) / 2; }
    }

    /** A chat found by its name. [exact]: the row says that name and nothing more. */
    public record Row(int node, String name, String all, boolean exact) {}

    private static final Pattern SEARCH = Pattern.compile("\\b(search|find or start|jump to)\\b|(^|[/_:])search", Pattern.CASE_INSENSITIVE);
    private static final Pattern NOT_A_CHAT = Pattern.compile("(?i)^(search|see all|show more|more results)\\b|\\b(picture|photo|avatar|story)$");
    private static final Pattern SEND = Pattern.compile("(?i)^send( message| now| button)?$");
    private static final Pattern SEND_ID = Pattern.compile("(?i)(^|[/_:])(send(_?(button|btn|message|icon|message_button))?|(button|btn)_?send)$");
    private static final Pattern EMPTY = Pattern.compile("(?i)^(aa|message|(type|write|send) a message|type a message here|signal message|text message|message [@#]\\S+)(\\u2026|\\.{3})?$");
    private static final Pattern STATUS = Pattern.compile("(?i)^(active|online|offline|idle|away|busy|do not disturb|last seen|profile|chat|conversation|thread|details|view|open|button|heading|direct message|dm)\\b.*");

    /** Lower case letters and digits of any script, single spaces; "@" and "#" in front of a name do not count. */
    public static String plain(String s) {
        return Normalizer.normalize(s == null ? "" : s, Normalizer.Form.NFKD).replaceAll("\\p{M}+", "").toLowerCase(Locale.ROOT)
            .replaceAll("['\\u2019]", "").replaceAll("[^\\p{L}\\p{N}]+", " ").trim();
    }

    private static String words(String s) { return s == null ? "" : s.replaceAll("[\\s\\u00a0\\u200b-\\u200f\\u2060]+", " ").trim(); }

    private static boolean within(List<Node> all, int child, int ancestor) {
        for (int i = all.get(child).parent; i >= 0; i = all.get(i).parent) if (i == ancestor) return true;
        return false;
    }

    private static boolean inList(List<Node> all, int n) {
        for (int i = n; i >= 0; i = all.get(i).parent) if (all.get(i).scrolls) return true;
        return false;
    }

    /** The control itself, or what it sits in, that takes a press; -1 when there is none close by. */
    private static int press(List<Node> all, int n) {
        for (int i = n, up = 0; i >= 0 && up < 4; i = all.get(i).parent, up++) if (all.get(i).click) return i;
        return -1;
    }

    private static int height(List<Node> all) {
        int h = 0;
        for (Node n : all) h = Math.max(h, n.bottom);
        return h;
    }

    private static boolean search(Node n) {
        return SEARCH.matcher(n.hint).find() || SEARCH.matcher(n.id).find() || SEARCH.matcher(n.about).find()
            || SEARCH.matcher(n.text).find() && (!n.edit || n.hinting);
    }

    /** The box to type a name into, or -1. */
    public static int searchBox(List<Node> all) {
        int found = -1;
        for (int i = 0; i < all.size(); i++) {
            Node n = all.get(i);
            if (!n.edit || !search(n)) continue;
            if (found >= 0) return -1;
            found = i;
        }
        if (found >= 0) return found;
        // A search page whose one box has no label, at the top.
        for (int i = 0; i < all.size(); i++) {
            if (!all.get(i).edit) continue;
            if (found >= 0) return -1;
            found = i;
        }
        return found >= 0 && all.get(found).bottom < height(all) / 4 ? found : -1;
    }

    /** The button that opens search, or -1. The highest one: lists under it may offer their own. */
    public static int searchButton(List<Node> all) {
        int best = -1;
        for (int i = 0; i < all.size(); i++) {
            Node n = all.get(i);
            if (n.edit || !search(n)) continue;
            int p = press(all, i);
            if (p >= 0 && (best < 0 || all.get(p).top < all.get(best).top)) best = p;
        }
        return best;
    }

    /** "Sam Carter, Active now" is Sam Carter; "Sam Carter, Alex Lee" is a group, and stays whole. */
    private static String who(String about) {
        String[] part = about.split(",", 2);
        return (part.length == 2 && STATUS.matcher(part[1].trim()).matches() ? part[0] : about).trim();
    }

    /** The texts in a row, in order. */
    private static List<String> pieces(List<Node> all, int row) {
        List<String> out = new ArrayList<>();
        for (int i = row; i < all.size(); i++) {
            if (i != row && !within(all, i, row)) continue;
            Node n = all.get(i);
            if (!n.about.isBlank()) out.add(who(n.about));
            if (!n.text.isBlank()) out.add(n.text.trim());
        }
        return out;
    }

    /**
     * The chats on screen that [name] may mean: the rows whose own title is that name, else those
     * whose title starts with it ("Sam" for "Sam Carter"). The same row shown twice counts once.
     */
    public static List<Row> rows(List<Node> all, String name) {
        String want = plain(name);
        if (want.isEmpty()) return List.of();
        int tall = height(all) * 3 / 10;
        List<Row> found = new ArrayList<>();
        for (int i = 0; i < all.size(); i++) {
            Node n = all.get(i);
            if (!n.click || n.edit || n.bottom - n.top > tall) continue;
            boolean inside = false, box = false;
            for (Row r : found) inside |= within(all, i, r.node);
            for (int k = i + 1; k < all.size() && !box; k++) box = all.get(k).edit && within(all, k, i);
            if (inside || box) continue;
            List<String> said = pieces(all, i);
            if (said.isEmpty() || NOT_A_CHAT.matcher(said.get(0)).find() && said.size() == 1) continue;
            Row hit = null;
            for (String s : said.subList(0, Math.min(3, said.size()))) {
                if (NOT_A_CHAT.matcher(s).find()) continue;
                String p = plain(s);
                if (p.equals(want)) { hit = new Row(i, s, String.join("\n", said), true); break; }
                if (hit == null && p.startsWith(want + " ") && p.split(" ").length <= 6) hit = new Row(i, s, String.join("\n", said), false);
            }
            if (hit != null) found.add(hit);
        }
        boolean exact = found.stream().anyMatch(Row::exact);
        Map<String, Row> once = new LinkedHashMap<>();
        for (Row r : found) if (r.exact == exact) once.putIfAbsent(r.all, r);
        return new ArrayList<>(once.values());
    }

    /** The message box of an open chat, or -1: the one box in the lower part that is not a search. */
    public static int composer(List<Node> all) {
        int found = -1, h = height(all);
        for (int i = 0; i < all.size(); i++) {
            Node n = all.get(i);
            if (!n.edit || search(n) || n.bottom < h * 2 / 5) continue;
            if (found >= 0) return -1;
            found = i;
        }
        return found;
    }

    /** What is typed in [box]; its own hint is nothing. */
    public static String typed(Node box) {
        String t = words(box.text);
        return box.hinting || t.equals(words(box.hint)) || EMPTY.matcher(t).matches() ? "" : t;
    }

    public static boolean holds(Node box, String message) { return words(box.text).equals(words(message)); }

    /** The names at the top of the open chat, above its messages and over its box; best first. */
    public static List<String> titles(List<Node> all) {
        int c = composer(all);
        List<String> out = new ArrayList<>();
        if (c < 0) return out;
        Node box = all.get(c);
        for (int i = 0; i < all.size(); i++) {
            Node n = all.get(i);
            if (n.edit || n.bottom > height(all) / 4 || n.right <= box.left || n.left >= box.right || inList(all, i)) continue;
            if (!n.text.isBlank()) out.add(n.text.trim());
            if (!n.about.isBlank() && !n.about.equals(n.text)) {
                out.add(who(n.about));
            }
        }
        return out;
    }

    /** The open chat is [name]'s. */
    public static boolean under(List<Node> all, String name) {
        String want = plain(name);
        for (String t : titles(all)) if (!want.isEmpty() && plain(t).equals(want)) return true;
        return false;
    }

    /** The one Send button beside the message box, or -1. */
    public static int send(List<Node> all) {
        int c = composer(all);
        if (c < 0) return -1;
        Node box = all.get(c);
        int reach = Math.max(box.bottom - box.top, height(all) / 12), found = -1;
        for (int i = 0; i < all.size(); i++) {
            Node n = all.get(i);
            if (n.edit || inList(all, i) && !inList(all, c)) continue;
            if (!SEND.matcher(n.about.trim()).matches() && !SEND.matcher(n.text.trim()).matches()
                && !(n.about.isBlank() && n.text.isBlank() && SEND_ID.matcher(n.id).find())) continue;
            if (n.middle() < box.top - reach || n.middle() > box.bottom + reach) continue;
            int p = press(all, i);
            if (p < 0 || p == found) continue;
            if (found >= 0) return -1;
            found = p;
        }
        return found;
    }

    /** The messages on screen that say [message]: as their text, or inside a description ("You, hello, 5:01 PM"). */
    public static List<Integer> said(List<Node> all, String message) {
        String want = words(message);
        List<Integer> out = new ArrayList<>();
        if (want.isEmpty()) return out;
        Pattern whole = Pattern.compile("(?<![\\p{L}\\p{N}])" + Pattern.quote(want) + "(?![\\p{L}\\p{N}])");
        for (int i = 0; i < all.size(); i++) {
            Node n = all.get(i);
            if (n.edit) continue;
            if (!words(n.text).equals(want) && !whole.matcher(words(n.about)).find()) continue;
            boolean counted = false;
            for (int had : out) counted |= within(all, i, had);
            if (!counted) out.add(i);
        }
        return out;
    }

    /** The control at [node] says it takes a message back for everyone, not only here. */
    public static boolean forEveryone(List<Node> all, int node) {
        for (String s : pieces(all, node)) if (plain(s).startsWith("unsend") || plain(s).endsWith("for everyone")) return true;
        return false;
    }

    private static final String[] GONE = {"unsend for everyone", "delete for everyone", "remove for everyone", "unsend message", "unsend", "delete message", "delete", "remove", "more"};

    /**
     * In a message's own menu, the control that takes it back for everyone, or leads there; -1 when
     * there is none. What only hides it on this phone is never picked.
     */
    public static int takeBack(List<Node> all) {
        for (String want : GONE) {
            for (int i = 0; i < all.size(); i++) {
                Node n = all.get(i);
                if (n.edit || !plain(n.text).equals(want) && !plain(n.about).equals(want)) continue;
                int p = press(all, i);
                if (p >= 0) return p;
            }
        }
        return -1;
    }
}
