package com.local.haley.agent;

import android.content.Context;
import com.k2fsa.sherpa.onnx.KeywordSpotter;
import com.k2fsa.sherpa.onnx.KeywordSpotterConfig;
import com.k2fsa.sherpa.onnx.OnlineModelConfig;
import com.k2fsa.sherpa.onnx.OnlineStream;
import java.io.BufferedReader;
import java.io.IOException;
import java.io.InputStreamReader;
import java.nio.charset.StandardCharsets;
import java.util.HashSet;
import java.util.Set;

/** Exact candidate detector for a serialized, trusted 16 kHz PCM source.
 * This class never acquires a microphone, changes settings or issues commands.
 */
final class HaleyKeywordProbe implements AutoCloseable {
    private static final String ASSETS = "voice/kws/";
    private static final String MATCH = "HALEY_CURRENT";
    private static final int RATE = 16000;
    private static final int MAX_SAMPLES = RATE * 12;
    private final KeywordSpotter detector;
    private OnlineStream stream;
    private String streamKeywords = "";
    private final boolean builtIn;
    private final HaleyWakeTokenizer.Candidate preparedCandidate;
    private boolean proofConsumed;
    private boolean closed;
    private boolean matched;
    private long samples;
    private boolean continuous;
    // Always-on listening: a streaming recogniser carries what it has heard so far, and after
    // minutes of room noise that history is all silence, so the first "Haley" is read against
    // it and missed while the second, said right after, is heard (owner: "it's just not active
    // the first time"). The stream is therefore started afresh every few seconds, and only in a
    // quiet moment so a phrase being spoken is never cut in two.
    private static final int FRESH_AFTER = RATE * 6, QUIET_FOR = RATE * 2 / 5;
    private long sinceFresh;
    private int quietRun;
    private float floor;
    private int freshened;

    // A second opinion before Haley opens. The always-on detector fires now and then on speech
    // that is not the phrase (the owner saw "listening" appear unasked). The last moments of
    // sound are kept in memory only, and a match counts when the same sound, played to a detector
    // with no history, is heard as the phrase again. The sound is wiped after every check.
    private static final int RECENT = RATE * 5 / 2;
    private final float[] recent = new float[RECENT];
    private int recentAt, recentHeld;
    private int doubted;

    private void keep(float[] audio) {
        for (float s : audio) {
            recent[recentAt] = s;
            recentAt = (recentAt + 1) % RECENT;
        }
        recentHeld = Math.min(RECENT, recentHeld + audio.length);
    }

    static final String DEFAULT_KEYWORDS = "▁HA LE Y @HALEY/▁HA IL E Y @HAILEY/▁HA Y LE Y @HAYLEY";

    private boolean isPhrase(String keyword) {
        return builtIn ? ("HALEY".equals(keyword) || "HAILEY".equals(keyword) || "HAYLEY".equals(keyword))
                : MATCH.equals(keyword);
    }

    /** True when the kept sound is heard as the phrase by a stream that starts from nothing. */
    private boolean heardAgain() {
        // Half a second of silence goes in front: a stream that starts in the middle of a word
        // misses the phrase (87 of 110 confirmed with it, against 79 of 112 without, same test).
        int lead = RATE / 2;
        float[] again = new float[lead + recentHeld + RATE / 2];
        int from = (recentAt - recentHeld + RECENT) % RECENT;
        for (int i = 0; i < recentHeld; i++) again[lead + i] = recent[(from + i) % RECENT];
        OnlineStream second = detector.createStream(streamKeywords);
        try {
            second.acceptWaveform(again, RATE);
            while (detector.isReady(second)) {
                detector.decode(second);
                if (isPhrase(detector.getResult(second).getKeyword())) return true;
            }
            return false;
        } finally {
            second.release();
            java.util.Arrays.fill(again, 0f);
            java.util.Arrays.fill(recent, 0f);
            recentHeld = 0;
        }
    }

    /** How often the always-on stream was started afresh (diagnostics). */
    int freshened() { return freshened; }

    /** True when this chunk is room noise, judged against the quietest level heard lately. */
    private boolean quiet(float[] audio) {
        double sum = 0;
        for (float s : audio) sum += s * s;
        float rms = (float) Math.sqrt(sum / audio.length);
        floor = floor == 0f ? rms : rms < floor ? 0.9f * floor + 0.1f * rms : floor * 1.002f;
        return rms <= floor * 2f + 1e-4f;
    }

    static HaleyKeywordProbe forBackground(Context assets, HaleyWakeTokenizer.Candidate active)
            throws IOException {
        HaleyKeywordProbe probe = active.pieces().isEmpty() ? forDefault(assets) :
                forCandidate(assets, active);
        probe.continuous = true;
        return probe;
    }

    static HaleyKeywordProbe forDefault(Context assets) throws IOException {
        // Retain three pinned pronunciations of the same two-word phrase.
        return new HaleyKeywordProbe(assets, null, null, true);
    }

    HaleyKeywordProbe(Context assets, String candidatePieces) throws IOException {
        this(assets, candidatePieces, null, false);
    }

    static HaleyKeywordProbe forCandidate(Context assets, HaleyWakeTokenizer.Candidate candidate)
            throws IOException {
        if (candidate == null) throw new IOException("Missing wake phrase candidate.");
        return new HaleyKeywordProbe(assets, candidate.pieces(), candidate, false);
    }

    private HaleyKeywordProbe(Context assets, String pieces,
            HaleyWakeTokenizer.Candidate candidateRecord, boolean builtIn) throws IOException {
        this.builtIn = builtIn;
        preparedCandidate = candidateRecord;
        // The default is "Haley" alone (owner, Dec 7), in its three spellings, given the same way
        // as an owner's own phrase; the pinned "Hey Haley" file stays only for its checksum.
        String candidate = builtIn ? DEFAULT_KEYWORDS : validatedKeywordLine(assets, pieces);
        final java.io.File outside = HaleyVoiceFiles.wakeDir(assets);
        HaleyVoiceFiles.need(assets, outside, HaleyKeywordProbe.ASSETS + "encoder.onnx", "The wake word model",
                HaleyVoiceFiles.WAKE_FOLDER);
        final String ASSETS = HaleyVoiceFiles.prefix(outside, HaleyKeywordProbe.ASSETS);
        OnlineModelConfig model = new OnlineModelConfig();
        model.getTransducer().setEncoder(ASSETS + "encoder.onnx");
        model.getTransducer().setDecoder(ASSETS + "decoder.onnx");
        model.getTransducer().setJoiner(ASSETS + "joiner.onnx");
        model.setTokens(ASSETS + "tokens.txt");
        model.setNumThreads(2);
        model.setProvider("cpu");
        KeywordSpotterConfig config = new KeywordSpotterConfig();
        config.setModelConfig(model);
        // Measured on 216 spoken "Haley" clips in six voices and 144 near-miss sentences: the
        // engine's defaults (0.25, 1.0) caught 79 with the second listen, these catch 125, and
        // the second listen still turned away every near miss.
        // "Haley" alone: measured Dec 7 on 324 clips with the name and 288 near misses (Bailey, Kaylee,
        // daily, hey lee, highly, lately...): 0.30/1.0 caught 187 with no false wake; 0.15/2.0 had 6.
        config.setKeywordsThreshold(builtIn ? 0.30f : 0.15f);
        config.setKeywordsScore(builtIn ? 1.0f : 2.0f);
        config.setKeywordsFile(ASSETS + "keywords_custom_base.txt");
        detector = new KeywordSpotter(HaleyVoiceFiles.assets(assets, outside), config);
        try {
            stream = detector.createStream(candidate);
            streamKeywords = candidate;
        } catch (RuntimeException | LinkageError error) {
            detector.release();
            throw error;
        }
    }

    static String validatedKeywordLine(Context assets, String pieces)
            throws IOException {
        if (pieces == null || pieces.length() > 200 ||
                !pieces.matches("[\u2581A-Z']+(?: [\u2581A-Z']+){0,31}")) {
            throw new IOException("Unsupported wake phrase tokens");
        }
        Set<String> dictionary = new HashSet<>();
        try (BufferedReader reader = new BufferedReader(new InputStreamReader(
                HaleyVoiceFiles.open(assets, HaleyVoiceFiles.wakeDir(assets), ASSETS, "tokens.txt"), StandardCharsets.UTF_8))) {
            for (String line; (line = reader.readLine()) != null;) {
                int separator = line.lastIndexOf(' ');
                if (separator > 0) dictionary.add(line.substring(0, separator));
            }
        }
        for (String token : pieces.split(" ")) {
            if (!dictionary.contains(token)) throw new IOException("Unknown wake phrase token");
        }
        return pieces + " @" + MATCH;
    }

    /** The input is mono PCM in [-1,1]; serial calls only; max 12 seconds per probe. */
    boolean accept(float[] audio) {
        if (closed) return false;
        if (matched) return true;
        if (audio == null || audio.length == 0 || audio.length > RATE ||
                (!continuous && audio.length > MAX_SAMPLES - samples)) return false;
        for (float sample : audio) {
            if (!Float.isFinite(sample) || sample < -1f || sample > 1f) return false;
        }
        samples += audio.length;
        if (continuous) {
            sinceFresh += audio.length;
            quietRun = quiet(audio) ? quietRun + audio.length : 0;
            if (sinceFresh >= FRESH_AFTER && quietRun >= QUIET_FOR) {
                OnlineStream old = stream;
                stream = detector.createStream(streamKeywords);
                old.release();
                sinceFresh = 0;
                quietRun = 0;
                freshened++;
            }
        }
        if (continuous) keep(audio);
        stream.acceptWaveform(audio, RATE);
        while (detector.isReady(stream)) {
            detector.decode(stream);
            String detected = detector.getResult(stream).getKeyword();
            if (isPhrase(detected)) {
                matched = true;
                break;
            }
        }
        if (matched && continuous) {
            boolean confirmed;
            try { confirmed = heardAgain(); }
            catch (RuntimeException | LinkageError failed) { confirmed = true; }
            HaleyDiagnostics.line(confirmed ? "wake match confirmed on a second listen"
                    : "wake match DOUBTED: not the phrase on a second listen, Haley stays closed (" + ++doubted + ")");
            if (!confirmed) rearm();
        }
        return matched;
    }

    /**
     * Ready to hear the phrase again after a match. Without this a matched probe answers "heard"
     * to every later sound, so the wake panel reopened whenever the owner spoke (seen Dec 5).
     */
    void rearm() {
        if (closed) return;
        matched = false;
        samples = 0;
        OnlineStream old = stream;
        stream = detector.createStream(streamKeywords);
        old.release();
    }

    /** Serialized with audio and close by the owning trial worker. */
    boolean consumeMatchFor(HaleyWakeTokenizer.Candidate candidate) {
        if (closed || builtIn || !matched || proofConsumed ||
                preparedCandidate == null || preparedCandidate != candidate) return false;
        proofConsumed = true;
        return true;
    }

    @Override public void close() {
        if (closed) return;
        closed = true;
        try { stream.release(); }
        finally { detector.release(); }
    }
}
