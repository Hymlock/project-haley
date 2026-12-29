package com.local.haley.agent;

import android.content.Context;

/** Known in-package engine used only in the explicit packaged-voice build. */
public final class PackagedVoiceSession implements HaleyVisibleVoice.Engine {
    private final VoiceConversation nativeVoice;
    public PackagedVoiceSession(Context context, HaleyVisibleVoice.Callbacks callbacks) {
        nativeVoice = new VoiceConversation(context, new VoiceConversation.Callbacks() {
            @Override public void onState(String state) { callbacks.event("state", state); }
            @Override public void onTranscript(String text) { callbacks.event("transcript", text); }
            @Override public void onBargeIn() { callbacks.event("barge", ""); }
            @Override public void onWakeAgain() { callbacks.event("wakeAgain", ""); }
            @Override public void onSpeechComplete(String id) { callbacks.event("spoken", id); }
            @Override public void onSpeechEnded(String id, String end) {
                switch (end) {
                    case "muted" -> callbacks.event("speechMuted", id);
                    case "failed" -> callbacks.event("speechFailed", id);
                    default -> callbacks.event("speechCancelled", id);
                }
            }
            @Override public void onCapture(String quality) { callbacks.event("capture", quality); }
            @Override public void onSecondReading(String id) { callbacks.event("secondReading", id); }
            @Override public void onBands(boolean output, String levels) {
                callbacks.event(output ? "speakerBands" : "micBands", levels);
            }
            @Override public void onCaptureOpened() { callbacks.event("captureOpened", ""); }
            @Override public void onCaptureEnd() { callbacks.event("captureEnd", ""); }
            @Override public void onPlaybackRequested(String id) { callbacks.event("playbackRequested", id); }
            @Override public void onStopped(String reason) { callbacks.stopped(reason); }
        });
    }
    /** Called by name from HaleyVisibleVoice.warmListener. True on a phone that needs things ready beforehand. */
    public static boolean warmListener(Context c) {
        VoiceConversation.warmListener(c);
        return VoiceConversation.slowListener(c);
    }
    @Override public void visualize(boolean on) { nativeVoice.visualize = on; }
    @Override public boolean start() { return nativeVoice.start(); }
    @Override public boolean startPlaybackOnly(java.util.function.BooleanSupplier allowed) {
        return nativeVoice.startPlaybackOnly(allowed);
    }
    @Override public void stop() { nativeVoice.stop(); }
    // Every native voice speaks clean words (see HaleySpeechClean).
    @Override public String speak(String text) { return nativeVoice.speak(HaleySpeechClean.forSpeech(text)); }
    @Override public String speakOpen(String first) { return nativeVoice.speakOpen(HaleySpeechClean.forSpeech(first)); }
    @Override public void more(String id, String words, boolean last) {
        nativeVoice.more(id, words.isBlank() ? "" : HaleySpeechClean.forSpeech(words), last);
    }
    @Override public boolean cancelSpeech() { return nativeVoice.cancelSpeech(); }
    @Override public void keepAlive() { nativeVoice.keepAlive(); }
    @Override public void hearing(boolean on) { nativeVoice.hearing(on); }
    @Override public void unnamed(boolean on) { nativeVoice.unnamed(on); }
    @Override public void waitFor(long ms) { nativeVoice.waitFor(ms); }
}
