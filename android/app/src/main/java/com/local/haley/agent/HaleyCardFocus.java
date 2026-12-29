package com.local.haley.agent;

import java.util.ArrayList;
import java.util.List;
import java.util.function.Predicate;

/**
 * The one card order the wake panel and its card layer share: panel cards
 * (sound, code, document; native views) and layer cards (pictures on the Flutter card layer)
 * in a single back-to-front stack. Raising, reattaching and closing on either side update it,
 * and "this card" is the top card that is still visible. Creation times play no part.
 *
 * Keys: {@code p:<n>} for a panel card, {@code l:<id>} for a layer card (PictureCard.id).
 * Plain Java so the PC checks run it (tool/verify_card_focus.ps1).
 */
final class HaleyCardFocus {
    static final String PANEL = "p:", LAYER = "l:";

    /** In the order they were opened, so "card two" counts sounds and pictures alike. */
    private final List<String> opened = new ArrayList<>();
    /** Back to front: the last key is the card in front. */
    private final List<String> order = new ArrayList<>();
    /** The layer's own order as it last reported it, back to front. */
    private List<String> layer = List.of();

    static String layerKey(int id) { return LAYER + id; }
    static boolean isPanel(String key) { return key != null && key.startsWith(PANEL); }

    /** A card was opened or brought to the front. */
    synchronized void raise(String key) {
        if (!opened.contains(key)) opened.add(key);
        order.remove(key);
        order.add(key);
    }

    /** A card was sent to the back. */
    synchronized void lower(String key) {
        if (order.remove(key)) order.add(0, key);
    }

    /** A card was closed. */
    synchronized void close(String key) { order.remove(key); opened.remove(key); }

    /** The panel was built again: none of its old cards are left. */
    synchronized void closePanel() { order.removeIf(HaleyCardFocus::isPanel); opened.removeIf(HaleyCardFocus::isPanel); }

    /**
     * The layer's cards back to front, as the layer reports them after every change: a card
     * shown or closed, a card raised, and the whole list again when the surface reattaches.
     * New cards go in front; a card raised to the front of the layer comes to the front of
     * all; the rest keep their places, in the layer's own order.
     */
    synchronized void layer(List<String> now) {
        order.removeIf(k -> k.startsWith(LAYER) && !now.contains(k));
        opened.removeIf(k -> k.startsWith(LAYER) && !now.contains(k));
        // Several at once (a card table shown again) come in their own order of making.
        now.stream().filter(k -> !opened.contains(k))
                .sorted(java.util.Comparator.comparingInt(HaleyCardFocus::made)).forEach(opened::add);
        String oldTop = layer.isEmpty() ? null : layer.get(layer.size() - 1);
        String newTop = now.isEmpty() ? null : now.get(now.size() - 1);
        for (String k : now) if (!order.contains(k)) order.add(k);
        // Raised on the layer: a different card in front while the old front one is still open.
        // (When the front one closed, the next one is only uncovered, not raised.)
        if (newTop != null && oldTop != null && !newTop.equals(oldTop) && now.contains(oldTop)) raise(newTop);
        // The layer's own order among its cards, in the places the layer's cards hold now.
        int at = 0;
        for (int i = 0; i < order.size(); i++)
            if (order.get(i).startsWith(LAYER)) order.set(i, now.get(at++));
        layer = List.copyOf(now);
    }

    /** The card in front among those {@code visible} accepts, or null. */
    synchronized String top(Predicate<String> visible) {
        for (int i = order.size() - 1; i >= 0; i--)
            if (visible.test(order.get(i))) return order.get(i);
        return null;
    }

    private static int made(String key) {
        try { return Integer.parseInt(key.substring(LAYER.length())); } catch (NumberFormatException odd) { return 0; }
    }

    /** Every open card, the first opened first. */
    synchronized List<String> opened() { return List.copyOf(opened); }

    /** Back to front, for checks and logs. */
    synchronized List<String> order() { return List.copyOf(order); }
}
