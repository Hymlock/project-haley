package com.local.haley.agent;

import java.util.*;
import java.util.function.*;

// Called only on the tap worker. Rolling samples never leave this process.
final class HaleySoundWindow {
    interface Model { Set<String> classify(float[] samples); void close(); }
    private final float[] pcm = new float[64000];
    private final Map<String,Long> last = new HashMap<>();
    private Set<String> previous = Collections.emptySet();
    private int used;
    private long received;
    private long first, second, previousFirst;
    private final Map<String,Long> lastToken = new HashMap<>();

    void replaced() {
        clear();
        last.clear();
        lastToken.clear();
    }

    static String category(String name) {
        return switch (name.toLowerCase(Locale.ROOT).replace("\"","").trim()) {
            case "doorbell", "ding-dong", "ding dong" -> "doorbell";
            case "knock" -> "knock";
            case "smoke detector, smoke alarm", "fire alarm", "alarm", "alarm clock" -> "alarm";
            case "siren" -> "siren";
            case "baby cry, infant cry", "baby cry" -> "baby";
            case "dog", "bark", "bow-wow" -> "dog";
            case "glass", "shatter" -> "glass";
            case "water", "water tap, faucet", "water tap", "sink (filling or washing)" -> "water";
            case "telephone", "telephone bell ringing", "ringtone" -> "phone";
            default -> null;
        };
    }

    void clear() {
        Arrays.fill(pcm, 0f);
        used = 0;
        previous = Collections.emptySet();
    }

    void feed(float[] samples, long now, Model model, Consumer<String> emit) {
        feed(samples, now, 0, model, (k, t) -> true, (k, t) -> { emit.accept(k); return true; });
    }

    // Both overlapping four-second windows must follow the stream boundary.
    // The previous window's oldest sample is the start of the evidence.
    void feed(float[] samples, long now, long token, Model model,
              BiPredicate<String,Long> current, BiPredicate<String,Long> emit) {
        if (now - received > 1000) clear();
        received = now;
        int offset = 0;
        while (offset < samples.length) {
            int n = Math.min(pcm.length - used, samples.length - offset);
            if (used == 0) first = token;
            if (used <= pcm.length/2 && used+n > pcm.length/2) second = token;
            System.arraycopy(samples, offset, pcm, used, n);
            offset += n;
            used += n;
            if (used != pcm.length) continue;
            double energy = 0;
            for (float x : pcm) energy += x*x;
            Set<String> hits = energy > pcm.length * 0.000001
                ? model.classify(pcm) : Collections.emptySet();
            for (String key : hits) {
                String stream = "sound_" + key;
                if (!previous.contains(key) || !current.test(stream, previousFirst)) continue;
                if (last.containsKey(key) && now - last.get(key) < 60000 &&
                        current.test(stream, lastToken.get(key))) continue;
                if (emit.test(stream, previousFirst)) {
                    last.put(key, now);
                    lastToken.put(key, previousFirst);
                }
            }
            previous = hits;
            previousFirst = first;
            first = second;
            used = pcm.length/2;
            System.arraycopy(pcm, used, pcm, 0, used);
            Arrays.fill(pcm, used, pcm.length, 0f);
        }
    }
}
