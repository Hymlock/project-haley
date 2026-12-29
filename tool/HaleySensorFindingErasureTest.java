package com.local.haley.agent;

import com.local.haley.agent.memory.SealedMemoryStore;
import java.lang.reflect.Method;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.Set;
import javax.crypto.KeyGenerator;
import org.json.JSONArray;
import org.json.JSONObject;

/** Exact persisted native findings gate; all records are synthetic. */
public final class HaleySensorFindingErasureTest {
    private static JSONObject item(String id, String stream, String filter) throws Exception {
        JSONObject q = new JSONObject().put("streams", new JSONArray().put(stream))
                .put("filters", filter == null ? new JSONArray()
                        : new JSONArray().put(new JSONObject().put("key", filter)));
        return new JSONObject().put("id", id).put("keys", new JSONArray().put("pressure_hpa")).put("query", q);
    }
    private static void require(boolean ok, String why) {
        if (!ok) throw new AssertionError(why);
    }
    public static void main(String[] args) throws Exception {
        KeyGenerator g = KeyGenerator.getInstance("AES");
        g.init(256);
        HaleySensorStore store = new HaleySensorStore(Files.createTempDirectory("haley-erased-findings").toFile(),
                new SealedMemoryStore.JcaAesGcm(g.generateKey()),
                new HaleySensorStoreTest.Mem(), HaleySensorStoreTest.kinds());
        store.open();
        long eraseAt = HaleySensorStoreTest.T0;
        store.forgetStreams(Set.of("light_lux"), eraseAt);
        JSONArray rows = new JSONArray().put(item("filter-only", "pressure_hpa", "light_lux"))
                .put(item("stream-only", "light_lux", null)).put(item("independent", "pressure_hpa", null));
        JSONObject blob = new JSONObject().put("at", eraseAt - 1).put("found", rows)
                .put("offeredId", "filter-only")
                .put("opinions", new JSONObject().put("filter-only", "yes").put("independent", "no"));
        Method scrub = HaleySensorRecord.class.getDeclaredMethod("filterSensorFindings", HaleySensorStore.class, byte[].class);
        scrub.setAccessible(true);
        byte[] clean = (byte[]) scrub.invoke(null, store, blob.toString().getBytes(StandardCharsets.UTF_8));
        JSONObject result = new JSONObject(new String(clean, StandardCharsets.UTF_8));
        require(result.getJSONArray("found").length() == 1, "only unrelated finding may survive; " + result);
        require(result.getJSONArray("found").getJSONObject(0).getString("id").equals("independent"),
                "unrelated finding preserved");
        require(!result.has("offeredId"), "affected offer removed");
        require(!result.getJSONObject("opinions").has("filter-only"), "affected opinion removed");
        require(result.getJSONObject("opinions").has("independent"), "unrelated opinion retained");
        blob.put("at", eraseAt + 1);
        byte[] fresh = (byte[]) scrub.invoke(null, store, blob.toString().getBytes(StandardCharsets.UTF_8));
        require(new JSONObject(new String(fresh, StandardCharsets.UTF_8)).getJSONArray("found").length() == 3,
                "a later finding is not treated as erased history");
        store.forgetAll(eraseAt + 2);
        store.open();
        JSONObject oldFeedback = new JSONObject().put("at", eraseAt + 1)
                .put("found", new JSONArray()).put("offeredId", "old-offer")
                .put("opinions", new JSONObject().put("feedback-on-older-finding", "yes"));
        byte[] forgotten = (byte[]) scrub.invoke(null, store,
                oldFeedback.toString().getBytes(StandardCharsets.UTF_8));
        JSONObject empty = new JSONObject(new String(forgotten, StandardCharsets.UTF_8));
        require(!empty.has("offeredId"), "a full erase closes even an orphaned offer");
        require(!empty.has("opinions") || empty.getJSONObject("opinions").length() == 0,
                "a late whole-record blob must not restore orphaned feedback");
        System.out.println("8 persisted finding scope checks passed");
    }
}

