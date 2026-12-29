package com.local.haley.agent.models;

/**
 * What the owner has set and what the phone knows right now. Read fresh before every hop, retry
 * and probe: nothing here is cached by the router.
 */
public interface ModelSettings {
    enum Knows { YES, NO, UNKNOWN }

    /** The owner's Online switch. */
    boolean online();
    /** The right network for this hop is up (validated internet, or the owner's opted-in local server). */
    boolean reachable(Hop hop);
    /** A credential is present for this hop's provider. */
    boolean credential(Hop hop);
    /** The capability record for exactly this provider, model and key. */
    Knows can(Hop hop, Capability capability);
    /** Every privacy gate allows the parts this request needs to go to this hop. Missing labels deny. */
    boolean privacyAllows(Hop hop, Capability capability);

    /** "Phone only" for this capability: no network call of any kind. */
    boolean phoneOnly(Capability capability);
    /** The model the owner chose for this capability, else the main model, else null. */
    Hop preferred(Capability capability);
    /** The one backup the owner added for this capability, or null. */
    Hop backup(Capability capability);
    /** The phone's own model for this capability, or null when none is installed. */
    Hop phone(Capability capability);
    /** The phone model is loaded and free, so starting it early costs nothing. */
    boolean phoneReady(Capability capability);

    /** Owner setting (Dec 6): a request an online model declines is tried once, quietly, on the phone. */
    boolean retryRefusalOnPhone();
}
