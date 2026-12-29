package com.local.haley.agent;

/** Reject out-of-domain sensor values before a spoken fact is made. */
final class HaleySensorFactProof {
    private HaleySensorFactProof() {}

    static boolean scalar(String key, float[] values) {
        if (values == null || values.length == 0 || !Float.isFinite(values[0])) return false;
        float value = values[0];
        return switch (key) {
            case "light_lux" -> value >= 0;
            case "pressure_hpa" -> value > 0;
            case "room_c" -> value >= -273.15f;
            default -> false;
        };
    }
}
