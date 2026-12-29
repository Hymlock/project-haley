package com.local.haley.agent.camera;

import java.util.Objects;
import java.util.UUID;

/** A frozen frame belongs to one exact Activity launch; main thread only. */
final class HaleyCircleLaunch<T> {
    private String current;
    private T frame;
    private boolean claimed;

    String stage(T value) {
        String next = UUID.randomUUID().toString();
        current = next;
        frame = Objects.requireNonNull(value);
        claimed = false;
        return next;
    }

    T claim(String ticket) {
        if (!matches(ticket) || claimed) return null;
        T value = frame;
        frame = null;
        claimed = true;
        return value;
    }

    boolean held(String ticket) {
        return matches(ticket) && claimed;
    }

    boolean clear(String ticket) {
        if (!matches(ticket)) return false;
        current = null;
        frame = null;
        claimed = false;
        return true;
    }

    private boolean matches(String ticket) {
        return current != null && current.equals(ticket);
    }
}
