package com.local.haley.agent;

final class HaleySensorExportSourceTest {
    private static void require(boolean ok) {
        if (!ok) throw new AssertionError("Bluetooth export admitted the wrong source");
    }
    public static void main(String[] args) {
        String key = "gatt_bpm";
        require((key + ".senderA").equals(HaleySensorExportSource.exact("fixture-A", "fixture-A", key, key + ".senderA")));
        require(HaleySensorExportSource.exact("fixture-B", "fixture-A", key, key + ".senderB") == null);
        require(HaleySensorExportSource.exact("fixture-A", "fixture-A", key, key) == null);
        require(HaleySensorExportSource.exact("fixture-A", null, key, key + ".senderA") == null);
        require(HaleySensorExportSource.exact("", "", key, key + ".senderA") == null);
        require(key.equals(HaleySensorExportSource.exact("", "", key, key)));
        var keys = java.util.Set.of("light_lux", key, "gatt_body_c");
        var expected = java.util.Map.of(key, "fixture-A", "gatt_body_c", "");
        var good = HaleySensorExportSource.combined(keys, expected,
                (stream, actual) -> actual.isEmpty() ? stream : stream + ".senderA");
        require(java.util.Map.of("light_lux", "light_lux", key + ".senderA", key,
                "gatt_body_c", "gatt_body_c").equals(good));
        require(HaleySensorExportSource.combined(keys, java.util.Map.of(key, "fixture-A"),
                (stream, actual) -> stream + ".senderA") == null);
        require(HaleySensorExportSource.combined(keys, expected,
                (stream, actual) -> stream.equals(key) ? null : stream) == null);
        require(HaleySensorExportSource.combined(keys, expected,
                (stream, actual) -> stream.equals(key) ? key : stream) == null);
        require(HaleySensorExportSource.combined(keys,
                java.util.Map.of(key, 42, "gatt_body_c", ""),
                (stream, actual) -> stream + ".senderA") == null);
        System.out.println("11 exact and combined Bluetooth export source checks passed");
    }
}