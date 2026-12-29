package com.local.haley.agent.models;

/** How a hop ended when it did not end well. The class alone decides what happens next. */
public enum ErrorClass {
    NETWORK, TIMEOUT, SERVER, RATE_LIMIT, AUTH, CONTEXT_TOO_LONG, BAD_OUTPUT, UNSUPPORTED,
    /** The model declined the request. A result, not an outage. */
    REFUSED,
    /** A policy outcome that could not be read clearly. Never treated as an outage. */
    UNKNOWN_POLICY,
    CANCELLED;

    /** A failure of the service, not of the request: the next hop may answer, and the breaker counts it. */
    public boolean outage() {
        return this == NETWORK || this == TIMEOUT || this == SERVER || this == RATE_LIMIT || this == AUTH;
    }

    /** The request itself may still be answered elsewhere, without the breaker counting it. */
    public boolean mismatch() {
        return this == CONTEXT_TOO_LONG || this == BAD_OUTPUT || this == UNSUPPORTED;
    }
}
