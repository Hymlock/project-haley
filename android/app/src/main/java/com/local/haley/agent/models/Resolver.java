package com.local.haley.agent.models;

import java.util.ArrayList;
import java.util.List;

/**
 * The one place that decides where a request may go (plan §2). Nothing else picks a hop.
 *
 * <pre>
 * Phone only            -> the phone
 * A preferred model     -> it (if eligible), the backup (if the owner added one and it is eligible), the phone
 * Nothing set           -> the phone
 * </pre>
 * At most two online hops; the phone slot is always last and is not counted.
 */
public final class Resolver {
    private final ModelSettings settings;
    private final Breakers breakers;

    public Resolver(ModelSettings settings, Breakers breakers) {
        this.settings = settings;
        this.breakers = breakers;
    }

    /** Checked immediately before a call, and again before every retry. */
    public boolean eligible(Hop hop, Capability c, long now) {
        if (hop == null) return false;
        if (hop.phone) return true;
        return settings.online()
                && !settings.phoneOnly(c)
                && settings.reachable(hop)
                && settings.credential(hop)
                && settings.can(hop, c) == ModelSettings.Knows.YES
                && breakers.closed(hop, c, now)
                && settings.privacyAllows(hop, c);
    }

    public List<Hop> chain(Capability c, long now) {
        List<Hop> chain = new ArrayList<>(3);
        if (!settings.phoneOnly(c)) {
            Hop first = settings.preferred(c);
            if (first != null && !first.phone && eligible(first, c, now)) chain.add(first);
            Hop backup = settings.backup(c);
            if (backup != null && !backup.phone && !backup.equals(first) && eligible(backup, c, now)) chain.add(backup);
        }
        Hop phone = settings.phone(c);
        if (phone != null) chain.add(phone);
        return chain;
    }
}
