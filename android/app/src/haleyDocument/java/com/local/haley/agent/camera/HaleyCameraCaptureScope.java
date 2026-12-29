package com.local.haley.agent.camera;

import java.util.Objects;

/** One voice-triggered shutter admission for one live preview and lens. Main-thread owned. */
final class HaleyCameraCaptureScope {
    private long serial, active;
    private Object preview;
    private Boolean front;

    long begin() {
        cancel();
        active = ++serial;
        return active;
    }

    boolean current(long request) { return request != 0 && request == active; }

    boolean arm(long request, Object seen, Boolean facing) {
        if (!current(request) || seen == null || facing == null) return false;
        preview = seen;
        front = facing;
        return true;
    }

    boolean take(Long request, Object now, Boolean facing) {
        if (request == null || !current(request) || preview == null
                || preview != now || !Objects.equals(front, facing)) return false;
        cancel();
        return true;
    }

    void rebound(Object source) {
        if (preview == source) cancel();
    }

    void cancel() {
        active = 0;
        preview = null;
        front = null;
    }
}