package com.local.haley.agent.move;

import java.nio.charset.StandardCharsets;
import org.json.JSONException;
import org.json.JSONObject;

final class Check {
    public static void main(String[] args) throws Exception {
        String original = "{\"schema\":2,\"floor\":1,\"entries\":[{\"value\":\"tea 🌱\"}],"
                + "\"denied\":[\"old-mark\"],\"shadowEra\":\"1234567890abcdef1234567890abcdef\"}";
        var got = new JSONObject(MoveMemoryPayload.forDestination(original.getBytes(StandardCharsets.UTF_8)));
        if (got.has("shadowEra")) throw new AssertionError("source era was carried to destination");
        if (!"tea 🌱".equals(got.getJSONArray("entries").getJSONObject(0).getString("value"))
                || !"old-mark".equals(got.getJSONArray("denied").getString(0))) {
            throw new AssertionError("memory or forget evidence changed");
        }
        String older = "{ \"schema\": 2, \"floor\": 0, \"entries\": [] }";
        if (!older.equals(MoveMemoryPayload.forDestination(older.getBytes(StandardCharsets.UTF_8)))) {
            throw new AssertionError("legacy bytes did not need rewriting");
        }
        try {
            MoveMemoryPayload.forDestination("broken".getBytes(StandardCharsets.UTF_8));
            throw new AssertionError("unreadable Memory payload accepted");
        } catch (JSONException expected) {}
        if (MoveMemoryPayload.archiveVersion(original) != 1 ||
                MoveMemoryPayload.archiveVersion(original.replace("\"schema\":2", "\"schema\":3")) != 2 ||
                MoveMemoryPayload.archiveVersion(null) != 1) {
            throw new AssertionError("bad compatibility marker");
        }
        try {
            MoveMemoryPayload.archiveVersion(original.replace("\"schema\":2", "\"schema\":4"));
            throw new AssertionError("unknown future schema was accepted");
        } catch (JSONException expected) {}
        String local = "{\"schema\":3,\"shadowEra\":\"existing\",\"localHistoryRollover\":true,"
                + "\"layers\":{\"localHistoryRollover\":\"unrelated\"},\"denied\":[\"mark\"]}";
        var exported = new JSONObject(MoveMemoryPayload.forExport(local));
        var imported = new JSONObject(MoveMemoryPayload.forDestination(local.getBytes(StandardCharsets.UTF_8)));
        for (var result : new JSONObject[]{exported, imported}) {
            if (result.has("localHistoryRollover")
                    || !"unrelated".equals(result.getJSONObject("layers").getString("localHistoryRollover"))
                    || !"mark".equals(result.getJSONArray("denied").getString(0))) {
                throw new AssertionError("outbound/inbound strip changed the wrong fields");
            }
        }
        if (!exported.has("shadowEra") || imported.has("shadowEra")
                || !older.equals(MoveMemoryPayload.forExport(older))) {
            throw new AssertionError("Move changed unrelated export or legacy behavior");
        }
        System.out.println("9 host Move compatibility and privacy checks passed");
    }
}
