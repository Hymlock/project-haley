package com.local.haley.agent;

import java.time.ZoneId;
import java.time.ZonedDateTime;
import java.time.format.DateTimeFormatter;
import java.util.HashMap;
import java.util.Locale;
import java.util.Map;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * "What time is it in Beijing": answered from the phone's own clock and its time zone table.
 *
 * Needs no internet and no permission. The chat model must never answer this (it once wrote
 * "[Insert Current Time in London]"). A place this table does not know returns null, so the
 * request goes on to the live lookup, which refuses plainly while offline.
 */
public final class HaleyWorldClock {
    private static final Pattern ASKED = Pattern.compile(
            "^(?:(?:hey |ok |okay )?(?:haley|jarvis) )?(?:(?:can|could) you )?(?:please )?(?:tell me )?(?:"
            + "what time is it|what(?:'s| is) the (?:current |local )?time|what time|the time|time|current time)"
            + "(?: right now| now)? (?:in|at|for|over in) (?:the )?([a-z .'-]{2,40}?)(?: right now| now| please)?$",
            Pattern.CASE_INSENSITIVE);
    /** Names people say that are not the zone's own city name. */
    private static final Map<String, String> ALIASES = new HashMap<>();
    /** Every zone the phone knows, by its city ("los angeles" for America/Los_Angeles). */
    private static final Map<String, String> CITIES = new HashMap<>();

    static {
        String[][] names = {
            {"beijing", "Asia/Shanghai"}, {"china", "Asia/Shanghai"}, {"shenzhen", "Asia/Shanghai"},
            {"india", "Asia/Kolkata"}, {"delhi", "Asia/Kolkata"}, {"new delhi", "Asia/Kolkata"}, {"mumbai", "Asia/Kolkata"},
            {"bangalore", "Asia/Kolkata"}, {"japan", "Asia/Tokyo"}, {"osaka", "Asia/Tokyo"}, {"korea", "Asia/Seoul"},
            {"south korea", "Asia/Seoul"}, {"uk", "Europe/London"}, {"u k", "Europe/London"}, {"england", "Europe/London"},
            {"britain", "Europe/London"}, {"scotland", "Europe/London"}, {"ireland", "Europe/Dublin"},
            {"france", "Europe/Paris"}, {"germany", "Europe/Berlin"}, {"munich", "Europe/Berlin"}, {"frankfurt", "Europe/Berlin"},
            {"spain", "Europe/Madrid"}, {"barcelona", "Europe/Madrid"}, {"italy", "Europe/Rome"}, {"milan", "Europe/Rome"},
            {"netherlands", "Europe/Amsterdam"}, {"sweden", "Europe/Stockholm"}, {"norway", "Europe/Oslo"},
            {"poland", "Europe/Warsaw"}, {"greece", "Europe/Athens"}, {"turkey", "Europe/Istanbul"},
            {"ukraine", "Europe/Kyiv"}, {"kiev", "Europe/Kyiv"}, {"egypt", "Africa/Cairo"}, {"kenya", "Africa/Nairobi"},
            {"nigeria", "Africa/Lagos"}, {"south africa", "Africa/Johannesburg"}, {"cape town", "Africa/Johannesburg"},
            {"israel", "Asia/Jerusalem"}, {"tel aviv", "Asia/Jerusalem"}, {"saudi arabia", "Asia/Riyadh"},
            {"uae", "Asia/Dubai"}, {"abu dhabi", "Asia/Dubai"}, {"pakistan", "Asia/Karachi"}, {"thailand", "Asia/Bangkok"},
            {"vietnam", "Asia/Ho_Chi_Minh"}, {"philippines", "Asia/Manila"}, {"indonesia", "Asia/Jakarta"},
            {"bali", "Asia/Makassar"}, {"taiwan", "Asia/Taipei"}, {"new zealand", "Pacific/Auckland"},
            {"hawaii", "Pacific/Honolulu"}, {"alaska", "America/Anchorage"}, {"california", "America/Los_Angeles"},
            {"la", "America/Los_Angeles"}, {"l a", "America/Los_Angeles"}, {"san francisco", "America/Los_Angeles"},
            {"seattle", "America/Los_Angeles"}, {"las vegas", "America/Los_Angeles"}, {"vegas", "America/Los_Angeles"},
            {"portland", "America/Los_Angeles"}, {"san diego", "America/Los_Angeles"}, {"arizona", "America/Phoenix"},
            {"colorado", "America/Denver"}, {"salt lake city", "America/Denver"}, {"texas", "America/Chicago"},
            {"dallas", "America/Chicago"}, {"houston", "America/Chicago"}, {"austin", "America/Chicago"},
            {"minneapolis", "America/Chicago"}, {"st louis", "America/Chicago"}, {"kansas city", "America/Chicago"},
            {"new orleans", "America/Chicago"}, {"nashville", "America/Chicago"}, {"nyc", "America/New_York"},
            {"florida", "America/New_York"}, {"miami", "America/New_York"}, {"boston", "America/New_York"},
            {"atlanta", "America/New_York"}, {"washington", "America/New_York"}, {"washington dc", "America/New_York"},
            {"dc", "America/New_York"}, {"philadelphia", "America/New_York"}, {"orlando", "America/New_York"},
            {"montreal", "America/Toronto"}, {"ottawa", "America/Toronto"}, {"calgary", "America/Edmonton"},
            {"mexico", "America/Mexico_City"}, {"brazil", "America/Sao_Paulo"}, {"rio", "America/Sao_Paulo"},
            {"rio de janeiro", "America/Sao_Paulo"}, {"argentina", "America/Argentina/Buenos_Aires"},
            {"chile", "America/Santiago"}, {"colombia", "America/Bogota"}, {"peru", "America/Lima"},
            {"russia", "Europe/Moscow"}, {"st petersburg", "Europe/Moscow"},
        };
        for (String[] n : names) ALIASES.put(n[0], n[1]);
        try {
            for (String id : ZoneId.getAvailableZoneIds()) {
                int slash = id.lastIndexOf('/');
                if (slash < 0 || id.startsWith("Etc/") || id.startsWith("SystemV/")) continue;
                CITIES.putIfAbsent(id.substring(slash + 1).replace('_', ' ').toLowerCase(Locale.ROOT), id);
            }
        } catch (RuntimeException noTable) { /* the aliases still work */ }
    }

    private HaleyWorldClock() {}

    /** The zone for a place as spoken, or null when it is not known. */
    static ZoneId zone(String place) {
        String p = place.toLowerCase(Locale.ROOT).replaceAll("[^a-z ]", " ").replaceAll("\\s+", " ").trim();
        String id = ALIASES.get(p);
        if (id == null) id = CITIES.get(p);
        if (id == null && p.endsWith(" city")) id = CITIES.get(p.substring(0, p.length() - 5));
        if (id == null) return null;
        try { return ZoneId.of(id); } catch (RuntimeException unknown) { return null; }
    }

    /** The spoken answer, or null when the words do not ask the time in a place it knows. */
    public static String answer(String said) { return answer(said, ZonedDateTime.now()); }

    static String answer(String said, ZonedDateTime now) {
        if (said == null) return null;
        String words = said.toLowerCase(Locale.ROOT).replaceAll("[^a-z0-9' ]", " ").replaceAll("\\s+", " ").trim()
                // "Hey, Haley. What time is it in Tokyo?" as the recogniser writes it.
                .replaceFirst("^(?:(?:hey|hay|hi|ok|okay) )?(?:haley|hailey|hayley|jarvis) ", "");
        Matcher m = ASKED.matcher(words);
        if (!m.matches()) return null;
        String place = m.group(1).trim();
        ZoneId zone = zone(place);
        // "Tokyo Japan", "Paris France": the city alone is enough.
        for (int cut = place.lastIndexOf(' '); zone == null && cut > 0; cut = place.lastIndexOf(' ', cut - 1)) {
            zone = zone(place.substring(0, cut));
            if (zone != null) place = place.substring(0, cut);
        }
        if (zone == null) return null;
        ZonedDateTime there = now.withZoneSameInstant(zone);
        String day = there.toLocalDate().equals(now.toLocalDate()) ? ""
                : there.toLocalDate().isAfter(now.toLocalDate()) ? " tomorrow, " + there.format(DateTimeFormatter.ofPattern("EEEE", Locale.US))
                : " yesterday, " + there.format(DateTimeFormatter.ofPattern("EEEE", Locale.US));
        StringBuilder name = new StringBuilder();
        for (String part : place.split(" ")) {
            if (part.isEmpty()) continue;
            if (name.length() > 0) name.append(' ');
            name.append(part.matches("uk|la|dc|uae|nyc") ? part.toUpperCase(Locale.ROOT)
                    : Character.toUpperCase(part.charAt(0)) + part.substring(1));
        }
        return "It's " + there.format(DateTimeFormatter.ofPattern("h:mm a", Locale.US)) + day + " in " + name + ".";
    }
}
