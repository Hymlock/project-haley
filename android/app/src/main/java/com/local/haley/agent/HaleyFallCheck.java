package com.local.haley.agent;

import java.util.function.BooleanSupplier;

/** Owned by the context watch lock. Stale notices and timers cannot settle a later incident. */
final class HaleyFallCheck {
    private String token, name, number;
    void begin(String id, String who, String phone) {
        token = id;
        name = who;
        number = phone;
    }
    boolean pending() { return token != null; }
    boolean matches(String id) { return pending() && (id == null || token.equals(id)); }
    boolean cancel(String id) {
        if (!matches(id)) return false;
        token = null;
        return true;
    }
    boolean send(String id, boolean enabled, String who, String phone, BooleanSupplier send) {
        return cancel(id) && enabled && name.equals(who) && number.equals(phone) && !number.isBlank() && send.getAsBoolean();
    }
}
