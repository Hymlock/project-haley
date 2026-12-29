package com.local.haley.agent;

/** An enabled preference or a running service is not proof of a receiving microphone. */
final class HaleyWakeListeningProof {
    private HaleyWakeListeningProof() {}

    /** Report the observed state, not the acceptance of a request to start. */
    static String startReply(String phase) {
        return switch (phase) {
            case "LISTENING" -> "I'm receiving audio for the wake phrase.";
            case "WAITING" -> "Background wake is on, but isn't receiving audio yet.";
            case "PAUSED" -> "Background wake is still paused.";
            case "BLOCKED" -> "Android isn't letting background wake listen right now.";
            case "NOT_RUNNING", "OFF" -> "Background wake isn't listening yet. Open Wake phrase settings and tap Start.";
            default -> "I couldn't verify background wake listening.";
        };
    }

    static String phase(boolean wanted, boolean paused, boolean allowed, boolean running,
                        boolean activeLease, long sample, long now) {
        if (!wanted) return "OFF";
        if (paused) return "PAUSED";
        if (!allowed) return "BLOCKED";
        if (running && activeLease && sample > 0 && now >= sample && now - sample <= 750) {
            return "LISTENING";
        }
        return running ? "WAITING" : "NOT_RUNNING";
    }
}
