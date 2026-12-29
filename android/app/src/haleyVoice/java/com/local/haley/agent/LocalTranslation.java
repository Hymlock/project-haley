package com.local.haley.agent;

import java.io.IOException;

/**
 * Narrow legacy JNI binding. The donor binary exports LocalTranslation's symbol;
 * no translation UI, model, provider, or network behavior is linked from here.
 */
final class LocalTranslation {
    static { HaleyEngines.load("haley_tokenizer"); } // missing: the calls below say so (LinkageError)
    private LocalTranslation() {}
    static native byte[][] encodePieces(byte[] model, byte[] text) throws IOException;
    static native byte[] decodePieces(byte[] model, byte[][] pieces) throws IOException;
}
