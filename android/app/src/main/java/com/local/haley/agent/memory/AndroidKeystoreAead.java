package com.local.haley.agent.memory;

import android.os.Build;
import android.security.keystore.KeyGenParameterSpec;
import android.security.keystore.KeyProperties;
import java.security.GeneralSecurityException;
import java.security.KeyStore;
import javax.crypto.KeyGenerator;
import javax.crypto.SecretKey;

/**
 * Owner-memory key: AES-256-GCM, generated inside Android Keystore (hardware
 * backed where the device has it), never exported, randomized IVs enforced.
 * No user-authentication binding: Haley must recall by voice with the screen
 * off. Whether memory may be read while the device is locked is a pending
 * owner decision, so {@code unlockedDeviceRequired} is a constructor choice.
 */
public final class AndroidKeystoreAead {
  public static final String ALIAS = "haley.owner_memory.v1";

  private AndroidKeystoreAead() {}

  public static SealedMemoryStore.Aead getOrCreate(boolean unlockedDeviceRequired) throws GeneralSecurityException {
    return getOrCreate(ALIAS, unlockedDeviceRequired);
  }

  /** A key of its own under [alias] (the sensor record writes while the phone is locked). */
  public static SealedMemoryStore.Aead getOrCreate(String alias, boolean unlockedDeviceRequired) throws GeneralSecurityException {
    final String ALIAS = alias;
    try {
      KeyStore ks = KeyStore.getInstance("AndroidKeyStore");
      ks.load(null);
      SecretKey key = (SecretKey) ks.getKey(ALIAS, null);
      if (key == null) {
        KeyGenParameterSpec.Builder b = new KeyGenParameterSpec.Builder(
                ALIAS, KeyProperties.PURPOSE_ENCRYPT | KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .setRandomizedEncryptionRequired(true);
        if (unlockedDeviceRequired && Build.VERSION.SDK_INT >= 28) b.setUnlockedDeviceRequired(true);
        KeyGenerator g = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore");
        g.init(b.build());
        key = g.generateKey();
      }
      return new SealedMemoryStore.JcaAesGcm(key);
    } catch (java.io.IOException e) {
      throw new GeneralSecurityException(e);
    }
  }
}
