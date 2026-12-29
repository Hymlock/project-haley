package com.local.haley.agent;

/** Identity of the one Home preview, including while its decoder loads. Confined to the UI thread. */
final class HaleyCardPlayback {
    record Request(String cardId) {}
    private Request active;

    Request begin(String cardId) {
        active = new Request(cardId);
        return active;
    }

    boolean current(Request expected) { return active != null && active == expected; }

    boolean forCard(String id) { return active != null && active.cardId().equals(id); }

    boolean active() { return active != null; }

    void clear() { active = null; }
}
