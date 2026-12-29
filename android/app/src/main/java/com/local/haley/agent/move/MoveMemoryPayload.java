package com.local.haley.agent.move;

import java.nio.charset.StandardCharsets;

import org.json.JSONException;
import org.json.JSONObject;

/** A Move carries sealed memory, never authority to publish a prior device's shadow. */
public final class MoveMemoryPayload {
    private MoveMemoryPayload() {}

    public static final int LEGACY_ARCHIVE_VERSION = 1;
    public static final int LONG_FACT_ARCHIVE_VERSION = 2;

    /** Old Move supports schema 1/2 only and rejects newer archive versions. */
    public static int archiveVersion(String snapshot) throws JSONException {
        if (snapshot == null) return LEGACY_ARCHIVE_VERSION;
        Object raw = new JSONObject(snapshot).get("schema");
        if (!(raw instanceof Integer)) throw new JSONException("invalid memory schema");
        return switch ((Integer) raw) {
            case 1, 2 -> LEGACY_ARCHIVE_VERSION;
            case 3 -> LONG_FACT_ARCHIVE_VERSION;
            default -> throw new JSONException("unsupported memory schema");
        };
    }

    private static final String LOCAL_ROLLOVER = "localHistoryRollover";

    public static String forExport(String original) throws JSONException {
        return sanitize(original, false);
    }

    public static String forDestination(byte[] bytes) throws JSONException {
        return sanitize(new String(bytes, StandardCharsets.UTF_8), true);
    }

    private static String sanitize(String original, boolean destination) throws JSONException {
        archiveVersion(original);
        JSONObject snapshot = new JSONObject(original);
        boolean changed = snapshot.has(LOCAL_ROLLOVER);
        snapshot.remove(LOCAL_ROLLOVER);
        if (destination && snapshot.has("shadowEra")) {
            snapshot.remove("shadowEra");
            changed = true;
        }
        return changed ? snapshot.toString() : original;
    }
}
