package com.local.haley.agent.models;

import java.util.Locale;

/**
 * The OpenAI-style chat wire that most providers speak (OpenAI, xAI, OpenRouter, Ollama and
 * others): the request body, how a stream is read, and what an error means. Pure functions, so
 * every rule here is tested against recorded replies on a PC.
 *
 * Reading a reply never trusts it: unknown shapes are ignored, and an error is only called
 * "unsupported" or "refused" when the provider says so in a recognised way. A 401, 429 or
 * malformed reply is never read as "this model cannot do that".
 */
public final class OpenAiWire {
    private OpenAiWire() {}

    /** One thing read from a line of a stream. */
    public static final class Event {
        public final String text;
        public final boolean done;
        public final ErrorClass error;
        private Event(String text, boolean done, ErrorClass error) { this.text = text; this.done = done; this.error = error; }
        static final Event NOTHING = new Event(null, false, null);
        static final Event DONE = new Event(null, true, null);
    }

    public static String chatBody(String model, String system, String user) {
        StringBuilder b = new StringBuilder("{\"model\":").append(Json.quote(model)).append(",\"stream\":true,\"messages\":[");
        if (system != null && !system.isEmpty()) b.append("{\"role\":\"system\",\"content\":").append(Json.quote(system)).append("},");
        return b.append("{\"role\":\"user\",\"content\":").append(Json.quote(user)).append("}]}").toString();
    }

    /** One line of a server-sent stream. */
    public static Event line(String line) {
        if (line == null || !line.startsWith("data:")) return Event.NOTHING;
        String data = line.substring(5).trim();
        if (data.isEmpty()) return Event.NOTHING;
        if (data.equals("[DONE]")) return Event.DONE;
        Object json = Json.parse(data);
        if (json == null) return Event.NOTHING; // a keep-alive or something not understood: not evidence of anything
        if (Json.at(json, "error") != null) return new Event(null, false, errorBody(0, data));
        String refusal = Json.text(json, "choices", 0, "delta", "refusal");
        if (refusal != null && !refusal.isEmpty()) return new Event(null, false, ErrorClass.REFUSED);
        String finish = Json.text(json, "choices", 0, "finish_reason");
        if ("content_filter".equals(finish)) return new Event(null, false, ErrorClass.REFUSED);
        String text = Json.text(json, "choices", 0, "delta", "content");
        return text == null || text.isEmpty() ? Event.NOTHING : new Event(text, false, null);
    }

    /** What an HTTP status and error body mean. */
    public static ErrorClass errorBody(int status, String body) {
        Object json = Json.parse(body);
        String code = lower(Json.text(json, "error", "code"));
        String type = lower(Json.text(json, "error", "type"));
        String message = lower(Json.text(json, "error", "message"));
        if (json != null && Json.at(json, "error") instanceof String flat) message = lower(flat);
        String all = code + " " + type + " " + message;

        if (status == 401 || status == 403 || all.contains("invalid_api_key") || all.contains("incorrect api key")) return ErrorClass.AUTH;
        if (status == 429 || all.contains("rate_limit") || all.contains("insufficient_quota")) return ErrorClass.RATE_LIMIT;
        if (status == 408 || status == 504) return ErrorClass.TIMEOUT;
        if (status >= 500) return ErrorClass.SERVER;
        if (all.contains("context_length") || all.contains("maximum context") || all.contains("too many tokens")) return ErrorClass.CONTEXT_TOO_LONG;
        if (all.contains("content_policy") || all.contains("content_filter") || all.contains("safety") || all.contains("moderation")) {
            return ErrorClass.REFUSED;
        }
        if (all.contains("policy")) return ErrorClass.UNKNOWN_POLICY; // policy-shaped but not a recognised refusal
        if (all.contains("model_not_found") || all.contains("does not support") || all.contains("not supported")
                || all.contains("unsupported") || all.contains("does not exist")) {
            return ErrorClass.UNSUPPORTED;
        }
        if (status >= 400) return ErrorClass.BAD_OUTPUT; // the request was not accepted as sent; another hop may take it
        return ErrorClass.SERVER; // an error object inside a 200 stream with nothing recognisable
    }

    private static String lower(String s) { return s == null ? "" : s.toLowerCase(Locale.ROOT); }
}
