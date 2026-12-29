package com.local.haley.agent;

import android.security.keystore.KeyGenParameterSpec;
import android.security.keystore.KeyProperties;

import java.security.KeyStore;

import javax.crypto.KeyGenerator;
import javax.crypto.SecretKey;

/**
 * The key the recorded wake clips are sealed with: AES-256-GCM, made inside the Android
 * Keystore (in the phone's secure hardware where it has it) and never exported, so a clip
 * copied off the phone cannot be opened anywhere else. It is not tied to the screen lock:
 * a wake is recorded while the phone is locked, as the wake itself is heard then.
 */
final class HaleyWakeClipKey {
    static final String ALIAS = "haley.wake_clips.v1";
    private static volatile HaleyWakeClips.Seal seal;

    private HaleyWakeClipKey() { }

    /** The seal, or null when the phone cannot make the key (then no clip is kept at all). */
    static HaleyWakeClips.Seal seal() {
        HaleyWakeClips.Seal s = seal;
        if (s != null) return s;
        synchronized (HaleyWakeClipKey.class) {
            if (seal != null) return seal;
            try {
                KeyStore store = KeyStore.getInstance("AndroidKeyStore");
                store.load(null);
                SecretKey key = (SecretKey) store.getKey(ALIAS, null);
                if (key == null) {
                    KeyGenerator maker = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore");
                    maker.init(new KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT | KeyProperties.PURPOSE_DECRYPT)
                            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                            .setKeySize(256)
                            .setRandomizedEncryptionRequired(true)
                            .build());
                    key = maker.generateKey();
                }
                seal = HaleyWakeClips.aes(key);
            } catch (java.security.GeneralSecurityException | java.io.IOException | RuntimeException unavailable) {
                return null;
            }
            return seal;
        }
    }
}
