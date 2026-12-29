package com.local.haley.agent.models;

/**
 * The only way a request reaches a model. Online hops go through the one gated network
 * transport; the phone hop is the on-phone model. A transport reports on the turn's scheduler.
 */
public interface Transport {
    interface Sink {
        void text(String chunk);
        void done();
        void failed(ErrorClass why);
    }

    interface Call {
        /** Stops the call. With {@code discardConnection} its socket is closed and never reused. */
        void cancel(boolean discardConnection);
    }

    Call start(Hop hop, Capability capability, String request, Sink sink);
}
