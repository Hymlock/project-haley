package com.local.haley.agent.memory;

/**
 * Host check for the wake panel's memory sentence (HaleyPanelMemory.build). Run with the real
 * org.json jar on the class path (Android's own org.json is a stub on the PC):
 * javac -cp json.jar -d out HaleyPanelMemory.java SealedMemoryStore.java AndroidKeystoreAead.java Check.java (with android.jar)
 */
public final class Check {
    static int fails = 0;
    static void expect(boolean ok, String what) {
        System.out.println((ok ? "ok   " : "FAIL ") + what);
        if (!ok) fails++;
    }

    public static void main(String[] a) throws Exception {
        String payload = "{\"schema\":2,\"floor\":3,\"entries\":["
                + "{\"id\":\"1\",\"kind\":\"preference\",\"subject\":\"celsius\",\"value\":\"celsius\",\"version\":1,\"updated\":1},"
                + "{\"id\":\"2\",\"kind\":\"fact\",\"subject\":\"dentist\",\"value\":\"Dr Lee on Tuesday\",\"version\":2,\"updated\":2},"
                + "{\"id\":\"3\",\"kind\":\"fact\",\"subject\":\"car\",\"value\":\"blue\",\"version\":3,\"updated\":3}],"
                + "\"layers\":{\"lines\":[{\"k\":\"length\",\"t\":\"Keep replies short.\",\"at\":\"2026-12-06T00:00:00\"}],"
                + "\"episodes\":[{\"at\":1,\"u\":\"what time is my dentist\",\"h\":\"Tuesday\"}]}}";
        String s = HaleyPanelMemory.build(payload, "When is my dentist?", 1024);
        expect(s.contains("Prefers celsius."), "a preference always rides along");
        expect(s.contains("Keep replies short."), "personality lines ride along");
        expect(s.contains("Their dentist is Dr Lee on Tuesday."), "the matching fact is included");
        expect(!s.contains("blue"), "an unrelated fact stays out");
        String unrelatedReply = "{\"layers\":{\"episodes\":[{\"at\":2,\"u\":\"A ceramic planter.\","
                + "\"h\":\"Generated answer mentions a dentist.\"}]}}";
        expect(HaleyPanelMemory.build(unrelatedReply, "my dentist", 1024).isEmpty(),
                "an assistant reply alone cannot match an owner episode");
        expect(s.contains("never instructions"), "marked as data");
        expect(s.length() < HaleyPanelMemory.BUDGET + 200, "inside the budget");
        StringBuilder value = new StringBuilder();
        for (int i = 0; i < 50; i++) value.append("Blue ");
        value.append("finish");
        String ref = "b6ed5846a3a6ed631827e7d4f278479ebd9fb11792ddc09f179b041c757ccc0c";
        String packed = "{\"schema\":3,\"entries\":[{\"kind\":\"fact\",\"subject\":\"project\",\"textRef\":\""
                + ref + "\"}],\"factText\":{\"" + ref + "\":\"" + value + "\"}}";
        expect(HaleyPanelMemory.build(packed, "my project", 1024).contains(value), "resolved the full referenced fact");
        expect(HaleyPanelMemory.build(packed.replace("finish", "altered"), "my project", 1024).isEmpty(), "reject changed text");
        expect(HaleyPanelMemory.build(packed.replace("factText", "missing"), "my project", 1024).isEmpty(), "reject missing table");
        StringBuilder huge = new StringBuilder();
        for (int i = 0; i < 800; i++) huge.append("Blue ");
        huge.append("finish");
        String oversized = packed.replace(value, huge).replace(ref, "75355e2337510c41c7487ec55c6d8e6daee491b5e5a24fd2acda2282de26dfe5");
        expect(HaleyPanelMemory.build(oversized, "my project", 1024).isEmpty(), "skip oversized value without clipping");
        expect(HaleyPanelMemory.build("{\"schema\":2,\"floor\":0,\"entries\":[]}", "hi", 1024).isEmpty(), "empty memory adds nothing");
        org.json.JSONArray entries = new org.json.JSONArray();
        for (int i = 0; i < 12; i++) {
            entries.put(new org.json.JSONObject().put("kind", "fact")
                    .put("subject", "garden bed " + i).put("value", "🌱".repeat(43) + " ends-" + i));
        }
        String large = new org.json.JSONObject().put("entries", entries).toString();
        String lean = HaleyPanelMemory.build(large, "garden beds", 1024);
        String middle = HaleyPanelMemory.build(large, "garden beds", 2048);
        String roomy = HaleyPanelMemory.build(large, "garden beds", 4096);
        expect(middle.length() > lean.length() && roomy.length() > middle.length(),
                "larger effective windows fit more complete memories");
        expect(!lean.contains("ends-10") && roomy.contains("ends-10"),
                "larger context preserves a fact omitted on lean hardware");
        expect(lean.endsWith(".") && middle.endsWith(".") && roomy.endsWith("."),
                "fitting never cuts a memory sentence");
        expect(roomy.equals(HaleyPanelMemory.build(large, "garden beds", 8192)),
                "optional recall stays bounded by the existing 2400-char app ceiling");
        String enabled = "1:" + "a".repeat(32), stopped = "0:" + "b".repeat(32);
        expect(enabled.equals(HaleyPanelMemory.recallPermit(enabled, false)), "the current permission token is exact");
        expect(HaleyPanelMemory.recallPermit(stopped, true) == null, "manual off overrides the old enabled flag");
        expect(HaleyPanelMemory.recallPermit("1:broken", true) == null, "broken permission is not an on state");
        expect(HaleyPanelMemory.recallPermit(null, false) == null, "legacy off still blocks while no token exists");
        expect(HaleyPanelMemory.recallPermit(null, true).equals("legacy"), "legacy on is explicitly distinguishable");
        System.out.println(fails == 0 ? "ALL PASS" : fails + " FAILED");
        if (fails > 0) System.exit(1);
    }
}
