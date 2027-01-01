package com.local.haley.agent.move;

import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.regex.Pattern;

/**
 * What goes along when Haley moves to another copy of herself, what never does, and how a value is
 * put right on arrival. Plain Java, tested on the PC; test/haley_move_policy_test.dart checks that
 * every store in the code is named here, so a new one cannot be forgotten.
 */
public final class MovePolicy {
  private MovePolicy() {}

  public static final String FLUTTER = "FlutterSharedPreferences";

  /** Android's own preference files that go along whole. */
  public static final Set<String> PREFS = Set.of("haley_wake", "haley_chat_model", "haley_models", "haley_own_models", "haley_reader",
      "haley_voice", "haley_clock", "haley_context_places", "haley_sensor_record",
      "haley_sensor_alerts", "haley_bubble", "haley_air_gestures", "haley_paired_sensors", "haley_gatt_history");

  /**
   * Those that stay: keys sealed to the old copy (moved one by one, by choice), the wireless
   * debugging pairing, folder grants Android gave the old copy, and what this phone's chip could do.
   */
  public static final Set<String> STAYING = Set.of("haley_secrets", "haley_adb", "haley_accel", "haley_engine", "haley-folder-access",
      "haley_photo_permission_ui", "haley_model_vault", "haley_chat_seen", "haley_doors", "haley_told", "haley_quiet_end",
      "haley_sensor_anchor", "haley_steps", "haley_voice_id",
      // A local cooldown belongs to the phone that attempted the reminder.
      "haley_reminder_delivery",
      // These live Android registrations belong to this device. Importing
      // them would rearm a pending location reminder or stop another player.
      "haley_place_reminders", "haley_media_sleep",
      // A manual microphone pause is a choice about this physical phone.
      "haley_wake_privacy",
      // How this phone runs her model, what its own Auto-start allows, the screen-control safety
      // net count and an armed Sentry all belong to this physical phone (Dec 30).
      "haley_model_host", "haley_autostart", "haley_screen_repair", "haley_sentry");

  /** Where a folder or file lives. */
  public enum Root { FILES, NO_BACKUP, FLUTTER }

  public record Place(Root root, String path, boolean rewrite) {
    public String key() { return root.name().toLowerCase(java.util.Locale.ROOT) + "/" + path; }
  }

  /**
   * Haley's own work: pictures, sounds, documents, studio history, projects, downloads from Drive,
   * books, the wake word and what she learned of the owner's voice. rewrite: its small text files
   * may name a place inside the old copy.
   */
  public static final List<Place> PLACES = List.of(
      new Place(Root.NO_BACKUP, "haley/generated", true),
      new Place(Root.NO_BACKUP, "haley/generated-audio", true),
      new Place(Root.FILES, "haley/studio", true),
      new Place(Root.FILES, "haley/outbox", false),
      new Place(Root.FILES, "haley/filed.list", false),
      new Place(Root.FILES, "haley_artifacts", true),
      new Place(Root.FILES, "studio_history", true),
      new Place(Root.FLUTTER, "Code", false),
      new Place(Root.FLUTTER, "Drive", false),
      new Place(Root.NO_BACKUP, "haley-reader", false),
      new Place(Root.NO_BACKUP, "haley-wake-v1", false),
      new Place(Root.NO_BACKUP, "wake-learning", false));

  /** Sign-ins and consents belong to the old copy; the rest is work in progress there. */
  private static final Pattern NEVER = Pattern.compile(
      "haley_accounts.*|haley_account_context_generation|haley_connectors.*|haley_google_online.*|haley_owner_check|haley_voice_id|haley_buy_twice|haley_tap_allow|haley_install_picked"
      + "|haley_setting_routes_proven_v1|haley_open_turn_v2|haley_live_chat_boundary_v1|haley_runs_v1|haley_parked_v1|haley_macro_active|haley_timers_v1|haley_clock_timers_v1"
      + "|haley_chat_astray|haley_digest_.*|files\\.trashed|files\\.lastTrash|telegram_offset|haley_move_.*"
      + "|haley_memory_recall_policy_v1|haley_memory_switch_recall|haley_memory_switch_shareOnline"
      + "|haley_photo_search|haley_photo_search_done|haley_photo_search_epoch"
      + "|ai_api_key|telegram_token|smart_home_ha_token|haley_home_token_bound_v1");
  private static final Pattern TELEGRAM = Pattern.compile("telegram_(?:enabled|allowed_chats|owner_chat)");

  /** Haley's own settings, by the name Dart knows them by. Telegram only when the owner ticked it. */
  public static boolean moves(String key, boolean telegram) {
    return !NEVER.matcher(key).matches() && (telegram || !TELEGRAM.matcher(key).matches());
  }

  /** The keys the owner is asked about. Sign-ins to accounts and connectors are never among them. */
  public static boolean isProviderKey(String secret) {
    return secret.startsWith("model_key_") || secret.equals("home_assistant_token");
  }

  /**
   * Haley's own places by name. "/com.old/" in a value becomes "/com.new/": the private folder and
   * the one under Android/data both end in the copy's id.
   */
  public static String rewrite(String text, String from, String to) {
    if (from.equals(to) || !text.contains(from)) return text;
    return Pattern.compile("(?<=/)" + Pattern.quote(from) + "(?=[/\"\\\\]|$)").matcher(text).replaceAll(java.util.regex.Matcher.quoteReplacement(to));
  }

  /** Settings as they arrive: places put right, and Telegram's remote off until the owner turns it on. */
  public static Map<String, Object> arriving(Map<String, Object> all, String from, String to) {
    Map<String, Object> out = new LinkedHashMap<>();
    for (Map.Entry<String, Object> e : all.entrySet()) {
      Object v = e.getValue();
      if (v instanceof String s) v = rewrite(s, from, to);
      else if (v instanceof Set<?> s) {
        Set<String> fixed = new java.util.LinkedHashSet<>();
        for (Object one : s) fixed.add(rewrite(String.valueOf(one), from, to));
        v = fixed;
      }
      out.put(e.getKey(), v);
    }
    if (out.containsKey("flutter.telegram_enabled")) out.put("flutter.telegram_enabled", false);
    return out;
  }

  /** A name inside an archive that stays inside its own folder. */
  public static boolean safe(String path) {
    if (path.isEmpty() || path.startsWith("/") || path.indexOf('\\') >= 0 || path.indexOf('\0') >= 0) return false;
    for (String part : path.split("/", -1)) if (part.isEmpty() || part.equals(".") || part.equals("..")) return false;
    return true;
  }

  // The notification listener and its private log belong to this phone,
  // including migration and a possibly interrupted staging file.
  private static final Set<String> LOCAL_DIGEST_FILES = Set.of(
      "haley-digest.v1", "haley-digest.v1.next", "haley-digest.json", "haley-digest.json.tmp");

  public static Place placeOf(String key) {
    int separator = key.indexOf('/');
    if (separator >= 0 && LOCAL_DIGEST_FILES.contains(key.substring(separator + 1))) return null;
    for (Place p : PLACES) if (key.equals(p.key()) || key.startsWith(p.key() + "/")) return p;
    return null;
  }
}
