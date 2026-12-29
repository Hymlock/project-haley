package com.local.haley.agent;

/** Display ownership follows this visible panel, not the background job queue. */
final class HaleyPanelDisplayPolicy {
    private HaleyPanelDisplayPolicy() {}

    static long holdMillis(boolean visible, boolean visibleCard, boolean working,
                           long idleMillis, long noCardMillis) {
        if (!visible) return 0;
        if (visibleCard) return Math.max(working ? 120_000 : 60_000, Math.min(600_000, idleMillis));
        return working ? 120_000 : noCardMillis;
    }
}
