package com.local.haley.agent;

import android.content.Context;

/**
 * Keyword-only local inference; does not own a microphone or retain audio. "Haley" uses the
 * trained detector on the phone; any other phrase uses the any-phrase spotter, until wake
 * learning has adopted that word's own trained head: then the built-in model's front end with
 * that head listens, and the spotter is its checker and its fallback.
 *
 * Wake learning is told which detector listens (its pin), sees every completed frame's score,
 * and has its say on each frame through HaleyWakeLearning.judge. Nothing it does can stop
 * listening: any failure there falls back to the detector's own answer, and a model that fails
 * five frames in a row hands over to the spotter as before.
 */
public final class PackagedBackgroundWake implements HaleyBackgroundWakeService.Detector {
    private final Context app;
    private final HaleyWakeTokenizer.Candidate active;
    private final boolean haley;
    private HaleyKeywordProbe probe;
    private HaleyTrainedWake trained;
    /** The custom word's own head is listening (on the built-in model's front end). */
    private boolean head;
    private boolean headFailed;

    public PackagedBackgroundWake(Context context) throws java.io.IOException {
        app = context.getApplicationContext();
        active = new HaleyWakePreference(context).active();
        haley = HaleyWakeWord.isHaley(HaleyWakeWord.id(active.label()));
        HaleyDiagnostics.init(app);
        trained = HaleyTrainedWake.forLabel(app, active.label());
        if (trained == null) spotter();
        else watch(trained);
        HaleyDiagnostics.line("wake detector: " + sourceLabel());
    }

    private void spotter() throws java.io.IOException {
        probe = HaleyKeywordProbe.forBackground(app, active);
        HaleyWakeLearning.detector(app, HaleyWakePin.SPOTTER, "", Float.NaN);
    }

    /** The trained detector for the word itself: learning gets its pin, its frame scores and its say on each frame. */
    private void watch(HaleyTrainedWake model) {
        HaleyWakeLearning.detector(app, HaleyWakePin.TRAINED, model.identity.modelHash(), model.line());
        model.observe(d -> { if (d.score() != null) HaleyWakeLearning.frame(d.session().hashCode(), d.seq(), d.score()); });
        model.judge((score, heard) -> HaleyWakeLearning.judge(score, heard, model::features));
    }

    /** Switches a custom word between the spotter and its own adopted head, whenever learning's choice changes. */
    private void follow() {
        boolean wanted = !haley && !headFailed && HaleyWakeLearning.headDetects();
        if (wanted == head || (trained != null && !head)) return;
        try {
            if (wanted) {
                HaleyTrainedWake model = HaleyTrainedWake.bundled(app);
                if (model == null) { headFailed = true; return; }
                // The model's own answer is for "Haley" and is never used here: only the word's head wakes her.
                model.judge((score, heard) -> {
                    try { return HaleyWakeLearning.judge(score, false, model::features); }
                    catch (RuntimeException | LinkageError failed) { headFailed = true; return false; }
                });
                trained = model;
                // The spotter stays beside the head: a word's own learning only ever adds wakes, so the
                // owner is never heard worse than on the first day.
                head = true;
                HaleyDiagnostics.line("wake detector: the word's own trained head");
            } else {
                if (probe == null) probe = HaleyKeywordProbe.forBackground(app, active);
                if (trained != null) trained.close();
                trained = null;
                head = false;
                HaleyDiagnostics.line("wake detector: spotter again");
            }
        } catch (java.io.IOException | RuntimeException | LinkageError failed) {
            headFailed = true;
            if (probe == null) throw new IllegalStateException("wake spotter unavailable", failed);
        }
    }

    @Override public boolean accept(float[] pcm) {
        follow();
        if (trained == null) return probe.accept(pcm);
        boolean hit = trained.accept(pcm);
        if (head && probe != null) hit |= probe.accept(pcm);
        if (trained.needsFallback()) {
            HaleyDiagnostics.line("wake trained detector invalid for five frames; spotter takes over");
            try { trained.close(); } catch (RuntimeException ignored) { }
            trained = null;
            head = false;
            headFailed = true;
            if (probe != null) return hit;
            try {
                spotter();
            } catch (java.io.IOException none) {
                throw new IllegalStateException("wake spotter unavailable", none);
            }
        }
        return hit;
    }
    @Override public String sourceLabel() {
        if (trained == null) return "Spotter (fallback)";
        if (head) return "Your wake word's trained detector";
        return "folder".equals(trained.identity.source())
                ? "Updated detector (models folder)" : "Built-in Haley detector";
    }
    @Override public void rearm() { if (trained != null) trained.rearm(); if (probe != null) probe.rearm(); }
    @Override public void close() { if (trained != null) trained.close(); if (probe != null) probe.close(); }
}
