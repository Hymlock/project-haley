package com.privateagent.private_agent

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Small secrets (haley/secrets), such as the Home Assistant token: sealed with an
 * AES-256-GCM key that lives in Android Keystore and never leaves it, stored in
 * Haley's private preferences as ciphertext only. Fixed names only, plus one key per model
 * provider (model_key_<provider>). Values are never logged.
 */
internal object HaleySecrets {
    private const val ALIAS = "haley.secrets.v1"
    private const val PREFS = "haley_secrets"
    private val NAMES = setOf("home_assistant_token", "telegram_token", "forget_key", "pc_link_secret")
    private val MODEL_KEY = Regex("model_key_[a-z0-9_]{1,24}")
    /** A connected account's refresh token or mail password (haley_accounts.dart). */
    private val ACCOUNT = Regex("account_(google|microsoft|mail)_[a-z0-9._%+@-]{3,120}")

    /** One sign-in to a connector (haley_connectors.dart): which one, and when it was made. */
    private val CONNECTOR = Regex("connector_[0-9a-f]{16}_[0-9]{1,20}")

    private fun allowed(name: String) =
        name in NAMES || MODEL_KEY.matches(name) || ACCOUNT.matches(name) || CONNECTOR.matches(name)
    /** Personal text kept in Flutter preferences (security sweep S-9): sealed, not stored here. */
    private val PREF = Regex("pref:[a-z0-9_.]{1,48}")

    fun seal(name: String, value: String): String {
        val c = Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.ENCRYPT_MODE, key()) }
        c.updateAAD(name.toByteArray())
        return Base64.encodeToString(c.iv + c.doFinal(value.toByteArray(Charsets.UTF_8)), Base64.NO_WRAP)
    }

    fun open(name: String, sealed: String): String? {
        val bytes = Base64.decode(sealed, Base64.NO_WRAP)
        if (bytes.size < 13) return null
        val c = Cipher.getInstance("AES/GCM/NoPadding")
        c.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, bytes, 0, 12))
        c.updateAAD(name.toByteArray())
        return String(c.doFinal(bytes, 12, bytes.size - 12), Charsets.UTF_8)
    }

    /** A model provider's key for the native transport, or null. */
    @JvmStatic fun modelKey(context: Context, provider: String): String? =
        runCatching { get(context, "model_key_$provider") }.getOrNull()?.takeIf { it.isNotEmpty() }

    private fun key(): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getKey(ALIAS, null) as? SecretKey)?.let { return it }
        val g = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        g.init(KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .setRandomizedEncryptionRequired(true)
            .build())
        return g.generateKey()
    }

    fun put(context: Context, name: String, value: String) {
        val c = Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.ENCRYPT_MODE, key()) }
        c.updateAAD(name.toByteArray())
        val sealed = c.iv + c.doFinal(value.toByteArray(Charsets.UTF_8))
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
            .putString(name, Base64.encodeToString(sealed, Base64.NO_WRAP)).apply()
    }

    fun get(context: Context, name: String): String? {
        val raw = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString(name, null) ?: return null
        val bytes = Base64.decode(raw, Base64.NO_WRAP)
        if (bytes.size < 13) return null
        val c = Cipher.getInstance("AES/GCM/NoPadding")
        c.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, bytes, 0, 12))
        c.updateAAD(name.toByteArray())
        return String(c.doFinal(bytes, 12, bytes.size - 12), Charsets.UTF_8)
    }

    @Synchronized private fun writeHomeAccess(context: Context, value: String,
                                                checked: Boolean, expected: String?): Boolean {
        val name = "home_assistant_token"
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        if (checked) {
            val ciphertext = prefs.getString(name, null)
            if (ciphertext != null && expected == null) return false
            if (ciphertext == null && expected != null) return false
            if (ciphertext != null && open(name, ciphertext) != expected) return false
        }
        val edit = prefs.edit()
        if (value.isEmpty()) edit.remove(name) else edit.putString(name, seal(name, value))
        return edit.commit()
    }

    fun register(context: Context, messenger: BinaryMessenger) {
        MethodChannel(messenger, "haley/secrets").setMethodCallHandler { call, result ->
            val ctx = context.applicationContext
            val name = call.argument<String>("name") ?: ""
            if (call.method == "seal" || call.method == "open") {
                if (!PREF.matches(name)) { result.success(null); return@setMethodCallHandler }
                val v = call.argument<String>("value") ?: ""
                runCatching { if (call.method == "seal") seal(name, v) else open(name, v) }
                    .onSuccess { result.success(it) }.onFailure { result.success(null) }
                return@setMethodCallHandler
            }
            if (!allowed(name)) { result.success(null); return@setMethodCallHandler }
            runCatching {
                when (call.method) {
                    "put" -> {
                        val v = call.argument<String>("value") ?: ""
                        if (v.isEmpty()) ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().remove(name).apply()
                        else put(ctx, name, v)
                        result.success(true)
                    }
                    "get" -> result.success(get(ctx, name))
                    "writeHomeAccess" -> result.success(name == "home_assistant_token" &&
                        writeHomeAccess(ctx, call.argument<String>("value") ?: "",
                            call.argument<Boolean>("checked") == true, call.argument<String>("expected")))
                    "remove" -> {
                        ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().remove(name).apply()
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }.onFailure { result.success(null) }
        }
    }
}
