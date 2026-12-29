package com.local.haley.agent;

import java.util.HashMap;
import java.util.HashSet;
import java.util.Map;
import java.util.Set;
import java.util.function.BiFunction;

/** No export may fall back to legacy/unassigned readings for a bonded sensor. */
final class HaleySensorExportSource {
    private HaleySensorExportSource() {}

    static Map<String, String> combined(Set<String> keys, Map<?, ?> expected,
            BiFunction<String, String, String> resolve) {
        if (keys == null || keys.isEmpty() || expected == null) return null;
        final Set<String> paired = new HashSet<>();
        for (String key : keys) if (key.startsWith("gatt_")) paired.add(key);
        if (paired.isEmpty() || !paired.equals(expected.keySet())) return null;
        final Map<String, String> aliases = new HashMap<>();
        for (String key : keys) {
            if (!paired.contains(key)) { aliases.put(key, key); continue; }
            final Object value = expected.get(key);
            if (!(value instanceof String source)) return null;
            final String alias = resolve.apply(key, source);
            if (exact(source, source, key, alias) == null) return null;
            aliases.put(alias, key);
        }
        return aliases;
    }

    static String exact(String selected, String expected, String key, String alias) {
        if (expected == null || !expected.equals(selected) || alias == null || key == null) return null;
        if (expected.isEmpty()) return key.equals(alias) ? alias : null;
        return alias.startsWith(key + ".") && alias.length() > key.length() + 1 ? alias : null;
    }
}