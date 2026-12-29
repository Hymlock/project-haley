package com.local.haley.agent.move;

import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.nio.charset.StandardCharsets;
import java.util.*;

/** The file that carries Haley over: what goes in comes out, and nothing else is ever accepted. */
public final class MoveArchiveTest {
  static int n;
  static void ok(boolean b, String why) { n++; if (!b) throw new AssertionError(why); }
  static final String WORDS = "apple river stone candle forest window";

  static byte[] make(Map<String, byte[]> all) throws Exception {
    ByteArrayOutputStream o = new ByteArrayOutputStream();
    try (MoveArchive.Writer w = new MoveArchive.Writer(o, WORDS, 1000)) {
      for (var e : all.entrySet()) w.entry(e.getKey(), e.getValue());
      w.finish();
    }
    return o.toByteArray();
  }
  static Map<String, byte[]> read(byte[] f, String words) throws Exception {
    Map<String, byte[]> out = new LinkedHashMap<>();
    MoveArchive.read(new ByteArrayInputStream(f), words, (name, size, in) -> out.put(name, in.readAllBytes()));
    return out;
  }
  static void refused(byte[] f, String words, MoveArchive.Refused.Why why, String what) throws Exception {
    try { read(f, words); } catch (MoveArchive.Refused r) { ok(why == null || r.why == why, what + ": " + r.why); return; }
    catch (java.io.IOException alsoNo) { ok(why == null, what + ": " + alsoNo); return; }
    throw new AssertionError("accepted: " + what);
  }

  public static void main(String[] a) throws Exception {
    Random r = new Random(7);
    for (int size : new int[] {0, 1, MoveArchive.CHUNK - 40, MoveArchive.CHUNK, MoveArchive.CHUNK + 1, 3 * MoveArchive.CHUNK + 17}) {
      byte[] big = new byte[size];
      r.nextBytes(big);
      Map<String, byte[]> in = new LinkedHashMap<>();
      in.put("memory", "SECRETSECRET".getBytes());
      in.put("file/files/haley/studio/ü.png", big);
      byte[] f = make(in);
      var out = read(f, "  Apple, RIVER stone-candle\nforest  window ");
      ok(out.keySet().equals(in.keySet()) && Arrays.equals(out.get("file/files/haley/studio/ü.png"), big), "round trip " + size);
      ok(!new String(f, StandardCharsets.ISO_8859_1).contains("SECRET"), "in the clear");
    }
    // Every total size around a chunk's edge, where the last chunk may be empty or full.
    for (int d = -60; d <= 5; d++) ok(read(make(Map.of("x", new byte[MoveArchive.CHUNK + d])), WORDS).get("x").length == MoveArchive.CHUNK + d, "edge " + d);

    byte[] big = new byte[2 * MoveArchive.CHUNK + 100];
    byte[] f = make(Map.of("x", big));
    refused(f, "apple river stone candle forest door", MoveArchive.Refused.Why.WRONG_WORDS, "wrong words");
    refused("not ours at all, but long enough to look at".getBytes(), WORDS, MoveArchive.Refused.Why.NOT_OURS, "another file");
    refused(new byte[3], WORDS, MoveArchive.Refused.Why.NOT_OURS, "tiny file");
    int chunk = MoveArchive.CHUNK + MoveArchive.TAG;
    for (int cut : new int[] {f.length - 1, MoveArchive.HEADER + chunk, MoveArchive.HEADER + 2 * chunk, MoveArchive.HEADER + chunk + 5}) {
      refused(Arrays.copyOf(f, cut), WORDS, null, "cut at " + cut);
    }
    for (int at : new int[] {14, 30, MoveArchive.HEADER + chunk + 9, f.length - 3}) {
      byte[] bad = f.clone();
      bad[at] ^= 1;
      refused(bad, WORDS, null, "changed at " + at);
    }
    byte[] swapped = f.clone();
    System.arraycopy(f, MoveArchive.HEADER, swapped, MoveArchive.HEADER + chunk, chunk);
    System.arraycopy(f, MoveArchive.HEADER + chunk, swapped, MoveArchive.HEADER, chunk);
    refused(swapped, WORDS, null, "chunks swapped");
    refused(Arrays.copyOf(f, f.length + 4), WORDS, null, "something added");
    ByteArrayOutputStream half = new ByteArrayOutputStream();
    try (MoveArchive.Writer w = new MoveArchive.Writer(half, WORDS, 1000)) { w.entry("x", big); }
    refused(half.toByteArray(), WORDS, null, "never finished");
    try (MoveArchive.Writer w = new MoveArchive.Writer(new ByteArrayOutputStream(), WORDS, 1000)) {
      w.entry("x", 10, new ByteArrayInputStream(new byte[4]));
      throw new AssertionError("a file that shrank went in");
    } catch (java.io.EOFException expected) { n++; }

    // Settings keep their kind.
    Map<String, Object> p = new LinkedHashMap<>();
    p.put("b", true); p.put("i", 7); p.put("l", 1L << 40); p.put("f", 1.5f); p.put("s", "héllo\n"); p.put("S", new LinkedHashSet<>(List.of("a", "b")));
    ok(MoveArchive.prefs(MoveArchive.prefs(p)).equals(p), "settings");

    // What goes.
    for (String k : List.of("haley_accounts", "haley_accounts_list", "haley_connectors", "haley_connectors_sign_in", "haley_google_online",
        "haley_google_online_consent", "haley_owner_check", "haley_setting_routes_proven_v1", "haley_macro_active", "telegram_token", "ai_api_key")) {
      ok(!MovePolicy.moves(k, true), k + " goes along");
    }
    for (String k : List.of("ai_max_tokens", "haley_experience", "haley_taught_skills_v1", "haley_learn_settings", "haley_default_weather",
        "haley_services_off", "haley.studio.graphs.v1", "ui_theme_mode", "haley_learned_settings_v1")) ok(MovePolicy.moves(k, false), k + " stays behind");
    for (String key : List.of("haley_memory_recall_policy_v1", "haley_memory_switch_recall", "haley_memory_switch_shareOnline")) {
      ok(!MovePolicy.moves(key, true), "a stale memory permission cannot travel: " + key);
    }
    ok(!MovePolicy.moves("haley_live_chat_boundary_v1", true), "live chat boundary must not travel");
    ok(!MovePolicy.moves("telegram_enabled", false) && MovePolicy.moves("telegram_enabled", true), "telegram by choice");
    ok(MovePolicy.isProviderKey("model_key_openai") && !MovePolicy.isProviderKey("account_google_x") && !MovePolicy.isProviderKey("connector_1"), "keys");

    String old = "com.local.haley.jarvislocalarmqa7", now = "com.hymlockgroves.haley";
    ok(MovePolicy.rewrite("[\"/data/user/0/" + old + "/files/a.png\",\"/storage/emulated/0/Android/data/" + old + "\"]", old, now)
        .equals("[\"/data/user/0/" + now + "/files/a.png\",\"/storage/emulated/0/Android/data/" + now + "\"]"), "places");
    ok(MovePolicy.rewrite("I read about " + old + " today /" + old + "x/", old, now).equals("I read about " + old + " today /" + old + "x/"), "only places");
    Map<String, Object> got = MovePolicy.arriving(new LinkedHashMap<>(Map.of("flutter.telegram_enabled", true, "flutter.x", "/a/" + old + "/b")), old, now);
    ok(got.get("flutter.telegram_enabled").equals(false) && got.get("flutter.x").equals("/a/" + now + "/b"), "arriving");

    for (String bad : List.of("", "/a", "a/../b", "..", "a//b", "a/", "a\\b", "./a")) ok(!MovePolicy.safe(bad), "unsafe " + bad);
    ok(MovePolicy.safe("files/haley/studio/a b.png"), "safe");
    ok(MovePolicy.placeOf("files/haley/studio/x.png") != null && MovePolicy.placeOf("files/haley/studioX/x") == null
        && MovePolicy.placeOf("no_backup/haley-wake-v1") != null && MovePolicy.placeOf("files/adb/key") == null, "places by name");
    System.out.println("move: " + n + " checks passed");
  }
}
