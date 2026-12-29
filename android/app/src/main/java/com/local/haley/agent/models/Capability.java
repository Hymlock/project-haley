package com.local.haley.agent.models;

/** What a model can be asked to do. Embeddings, the wake word and VAD are not here: they never leave the phone. */
public enum Capability {
    CHAT, PLANNER, CLASSIFY, VISION, CODING, REWRITE, MEMORY_EXTRACT,
    IMAGE_GENERATE, IMAGE_EDIT, SOUND, MUSIC, SONG, VIDEO, STT, TTS, TRANSLATE, OCR
}
