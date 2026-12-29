package com.local.haley.agent.models;

import java.util.Objects;

/** One place a request can be answered: an online provider and model, or the phone's own model. */
public final class Hop {
    public final boolean phone;
    public final String provider;
    public final String model;

    private Hop(boolean phone, String provider, String model) {
        this.phone = phone;
        this.provider = provider;
        this.model = model;
    }

    public static Hop online(String provider, String model) { return new Hop(false, provider, model); }
    public static Hop phone(String model) { return new Hop(true, "phone", model); }

    public String id() { return provider + "/" + model; }

    @Override public boolean equals(Object o) {
        return o instanceof Hop h && h.phone == phone && h.provider.equals(provider) && h.model.equals(model);
    }
    @Override public int hashCode() { return Objects.hash(phone, provider, model); }
    @Override public String toString() { return id(); }
}
