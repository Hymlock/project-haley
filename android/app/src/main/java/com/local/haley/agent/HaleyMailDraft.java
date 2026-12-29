package com.local.haley.agent;

import java.nio.charset.StandardCharsets;

/**
 * An email draft the card opens for review: the one address, subject and words out of the
 * {@code mailto:} link the headless turn returns (HaleyEmailRoute). They also go to the
 * composer as extras, since some mail apps read those and not the link's query. Plain Java
 * (no Android types) so the parse is checked off the phone. Nothing here sends anything.
 */
final class HaleyMailDraft {
    final String to;
    final String subject;
    final String body;

    private HaleyMailDraft(String to, String subject, String body) {
        this.to = to;
        this.subject = subject;
        this.body = body;
    }

    /** The draft in a {@code mailto:} link to exactly one plain address, or null. */
    static HaleyMailDraft read(String link) {
        if (link == null || !link.startsWith("mailto:") || link.length() > 8000) return null;
        String rest = link.substring(7);
        int q = rest.indexOf('?');
        String to = decode(q < 0 ? rest : rest.substring(0, q));
        if (to == null || !to.matches("[A-Za-z0-9._%+-]{1,64}@[A-Za-z0-9-]+(?:\\.[A-Za-z0-9-]+)*\\.[A-Za-z]{2,24}")) return null;
        String subject = "", body = "";
        if (q >= 0) {
            for (String pair : rest.substring(q + 1).split("&")) {
                int eq = pair.indexOf('=');
                if (eq <= 0) continue;
                String value = decode(pair.substring(eq + 1));
                if (value == null) return null;
                switch (pair.substring(0, eq).toLowerCase(java.util.Locale.ROOT)) {
                    case "subject" -> subject = value;
                    case "body" -> body = value;
                    default -> { /* cc, bcc and the rest are never taken from a link */ }
                }
            }
        }
        return new HaleyMailDraft(to, subject, body);
    }

    /** Percent-decoding only: a '+' stays a '+' (addresses may hold one). Null when malformed. */
    private static String decode(String s) {
        try {
            return java.net.URLDecoder.decode(s.replace("+", "%2B"), StandardCharsets.UTF_8);
        } catch (IllegalArgumentException malformed) {
            return null;
        }
    }
}