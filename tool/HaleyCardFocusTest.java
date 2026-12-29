package com.local.haley.agent;

import java.util.List;
import java.util.Set;

/** PC checks for HaleyCardFocus. Usage: java ... HaleyCardFocusTest */
public final class HaleyCardFocusTest {
    private static int passed;
    private static void check(boolean ok, String what) {
        if (!ok) throw new AssertionError(what);
        passed++;
    }

    public static void main(String[] args) {
        HaleyCardFocus f = new HaleyCardFocus();
        check(f.top(k -> true) == null, "nothing open: no card");

        // A panel card, then a picture on the layer: the picture is in front.
        f.raise("p:1");
        f.layer(List.of("l:1"));
        check("l:1".equals(f.top(k -> true)), "newest layer card in front");

        // Touching the panel card raises it over the picture.
        f.raise("p:1");
        check("p:1".equals(f.top(k -> true)), "raised panel card in front");

        // The layer reattaches and reports the same cards again: nothing moves.
        f.layer(List.of("l:1"));
        check("p:1".equals(f.top(k -> true)), "reattach keeps the order");

        // A second picture opens, then the first is raised on the layer.
        f.layer(List.of("l:1", "l:2"));
        check("l:2".equals(f.top(k -> true)), "new picture in front");
        f.raise("p:2");
        check("p:2".equals(f.top(k -> true)), "new panel card in front");
        f.layer(List.of("l:2", "l:1"));
        check("l:1".equals(f.top(k -> true)), "picture raised on the layer comes to the front of all");
        check(f.order().equals(List.of("p:1", "l:2", "p:2", "l:1")), "others keep their places: " + f.order());

        // Only visible cards count: the layer surface gone, or a panel card hidden.
        check("p:2".equals(f.top(k -> !k.startsWith(HaleyCardFocus.LAYER))), "layer not showing: top panel card");
        Set<String> hidden = Set.of("l:1", "p:2");
        check("l:2".equals(f.top(k -> !hidden.contains(k))), "skips hidden cards");

        // Closing on the layer and on the panel.
        f.layer(List.of("l:2"));
        check("p:2".equals(f.top(k -> true)), "closed picture leaves; the panel card behind it is in front");
        check(f.order().equals(List.of("p:1", "l:2", "p:2")), "closed picture gone: " + f.order());
        f.close("p:2");
        check("l:2".equals(f.top(k -> true)), "closed panel card leaves");

        // Send to back.
        f.lower("l:2");
        check("p:1".equals(f.top(k -> true)), "sent to back");
        f.lower("missing");
        check(f.order().equals(List.of("l:2", "p:1")), "lowering an unknown card adds nothing");

        // A rebuilt panel drops its cards; the layer's stay.
        f.closePanel();
        check(f.order().equals(List.of("l:2")), "panel rebuilt");
        f.layer(List.of());
        check(f.top(k -> true) == null, "all closed");

        // Raising on the layer among three keeps the layer order exactly.
        HaleyCardFocus g = new HaleyCardFocus();
        g.layer(List.of("l:1", "l:2", "l:3"));
        g.raise("p:1");
        g.layer(List.of("l:2", "l:3", "l:1"));
        check(g.order().equals(List.of("l:2", "l:3", "p:1", "l:1")), "layer order kept: " + g.order());
        check(HaleyCardFocus.isPanel("p:9") && !HaleyCardFocus.isPanel("l:9") && !HaleyCardFocus.isPanel(null), "key kinds");
        check(HaleyCardFocus.layerKey(7).equals("l:7"), "layer key");

        System.out.println("PASS " + passed + " checks");
    }
}
