package com.shocknight.finance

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

/** Local credentials are authenticated against their slot and never join a database snapshot. */
internal class Vault(context: Context) {
    private val slots = context.getSharedPreferences("private.encrypted", Context.MODE_PRIVATE)

    private companion object {
        const val alias = "shocknight.vault.v1"
        const val provider = "AndroidKeyStore"
        const val transform = "AES/GCM/NoPadding"
        val lock = Any()
    }

    private fun store() = KeyStore.getInstance(provider).apply { load(null) }

    private fun key(): SecretKey {
        val existing = store().getKey(alias, null) as? SecretKey
        if (existing != null) return existing
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, provider)
        generator.init(
            KeyGenParameterSpec.Builder(alias,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setKeySize(256)
                .setRandomizedEncryptionRequired(true)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .build()
        )
        return generator.generateKey()
    }

    fun read(name: String): String? = synchronized(lock) {
        val value = slots.getString(name, null) ?: return@synchronized null
        val bytes = Base64.decode(value, Base64.NO_WRAP)
        require(bytes.size >= 28)
        val cipher = Cipher.getInstance(transform)
        cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, bytes, 0, 12))
        cipher.updateAAD(name.toByteArray())
        cipher.doFinal(bytes, 12, bytes.size - 12).toString(Charsets.UTF_8)
    }

    fun write(name: String, value: String?) = synchronized(lock) {
        if (value == null) {
            check(slots.edit().remove(name).commit())
        } else {
            val cipher = Cipher.getInstance(transform)
            cipher.init(Cipher.ENCRYPT_MODE, key())
            cipher.updateAAD(name.toByteArray())
            check(cipher.iv.size == 12)
            val bytes = cipher.iv + cipher.doFinal(value.toByteArray())
            check(slots.edit().putString(name, Base64.encodeToString(bytes, Base64.NO_WRAP)).commit())
        }
    }

    fun attach(messenger: BinaryMessenger) {
        MethodChannel(messenger, "com.shocknight.finance/private",
            io.flutter.plugin.common.StandardMethodCodec.INSTANCE,
            messenger.makeBackgroundTaskQueue()).setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "read" -> result.success(read(call.arguments as String))
                    "write" -> {
                        write(requireNotNull(call.argument<String>("name")), call.argument("value"))
                        result.success(null)
                    }
                    "erase" -> synchronized(lock) {
                        check(slots.edit().clear().commit())
                        store().deleteEntry(alias)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            } catch (_: Exception) {
                result.error("vault_error", null, null)
            }
        }
    }
}
