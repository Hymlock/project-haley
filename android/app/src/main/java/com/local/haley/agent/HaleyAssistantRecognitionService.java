package com.local.haley.agent;

import android.content.Intent;
import android.os.RemoteException;
import android.speech.RecognitionService;
import android.speech.SpeechRecognizer;

/**
 * Android role metadata names a RecognitionService for compatibility. Haley's
 * in-app local speech is explicitly started by its visible consent flow instead.
 * This entry point declines external recognition and never opens a microphone.
 */
public final class HaleyAssistantRecognitionService extends RecognitionService {
    @Override protected void onStartListening(Intent request, Callback callback) {
        try { callback.error(SpeechRecognizer.ERROR_CLIENT); }
        catch (RemoteException ignored) { /* Caller already disconnected. */ }
    }

    @Override protected void onStopListening(Callback callback) {}
    @Override protected void onCancel(Callback callback) {}
}