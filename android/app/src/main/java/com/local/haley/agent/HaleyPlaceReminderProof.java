package com.local.haley.agent;

/** Pure delivery gate for the one-shot Android place reminder. */
final class HaleyPlaceReminderProof {
    private HaleyPlaceReminderProof() {}

    enum Edge { IGNORE, LEFT, CLAIM, BLOCKED }

    static boolean samePlace(String expected, double lat, double lon, String seen, double otherLat, double otherLon) {
        return expected != null && expected.equalsIgnoreCase(seen) && lat == otherLat && lon == otherLon;
    }

    static Edge edge(String phase, String epoch, String incoming, boolean outside, boolean entering, boolean canNotify) {
        if (!"armed".equals(phase) || epoch == null || !epoch.equals(incoming)) return Edge.IGNORE;
        if (!entering) return outside ? Edge.IGNORE : Edge.LEFT;
        if (!outside) return Edge.IGNORE;
        return canNotify ? Edge.CLAIM : Edge.BLOCKED;
    }
}
