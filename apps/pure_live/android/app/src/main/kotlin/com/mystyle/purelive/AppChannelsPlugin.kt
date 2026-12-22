package com.mystyle.purelive

import android.os.Handler
import android.os.Looper
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.security.KeyStore
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * The app's own channels that do not need an activity:
 * - `pure_live/secret_cipher`: seals cookies and passwords with an Android
 *   Keystore key (live_store's SecretCipher).
 */
internal class AppChannelsPlugin : FlutterPlugin {
    private val channels = mutableListOf<MethodChannel>()
    private var executor: ExecutorService? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        val pool = Executors.newFixedThreadPool(2)
        executor = pool
        val messenger = binding.binaryMessenger
        channel(messenger, "pure_live/secret_cipher") { call, result ->
            background(pool, result) { SecretCipherChannel.handle(call) }
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channels.forEach { it.setMethodCallHandler(null) }
        channels.clear()
        executor?.shutdownNow()
        executor = null
    }

    private fun channel(messenger: BinaryMessenger, name: String, handler: MethodChannel.MethodCallHandler) {
        channels += MethodChannel(messenger, name).also { it.setMethodCallHandler(handler) }
    }

    private fun background(pool: ExecutorService, result: MethodChannel.Result, work: () -> Any?) {
        val main = Handler(Looper.getMainLooper())
        pool.execute {
            try {
                val value = work()
                main.post {
                    if (value === NotImplemented) result.notImplemented() else result.success(value)
                }
            } catch (error: Throwable) {
                main.post { result.error("failed", error.message ?: error.javaClass.simpleName, null) }
            }
        }
    }
}

/** Marks a method the handler does not know. */
internal object NotImplemented

/**
 * AES-256-GCM under a non-exportable Android Keystore key. The secret's name
 * is the associated data, so a sealed value cannot be moved to another name.
 * Layout: 12-byte IV, then ciphertext and tag.
 */
internal object SecretCipherChannel {
    private const val KEY_ALIAS = "pure_live.secrets.v1"
    private const val IV_BYTES = 12
    private const val TAG_BITS = 128

    fun handle(call: MethodCall): Any? = when (call.method) {
        "seal" -> seal(call.argument<String>("ref")!!, call.argument<String>("plain")!!)
        "open" -> open(call.argument<String>("ref")!!, call.argument<ByteArray>("sealed")!!)
        else -> NotImplemented
    }

    @Synchronized
    private fun key(create: Boolean = false): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (store.getEntry(KEY_ALIAS, null) as? KeyStore.SecretKeyEntry)?.let { return it.secretKey }
        check(create) { "Stored encryption key is unavailable" }
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        generator.init(
            KeyGenParameterSpec.Builder(KEY_ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build(),
        )
        return generator.generateKey()
    }

    private fun seal(ref: String, plain: String): ByteArray {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key(create = true))
        cipher.updateAAD(ref.toByteArray(Charsets.UTF_8))
        val body = cipher.doFinal(plain.toByteArray(Charsets.UTF_8))
        return cipher.iv + body
    }

    private fun open(ref: String, sealed: ByteArray): String {
        require(sealed.size > IV_BYTES) { "Sealed value too short" }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(TAG_BITS, sealed, 0, IV_BYTES))
        cipher.updateAAD(ref.toByteArray(Charsets.UTF_8))
        return String(cipher.doFinal(sealed, IV_BYTES, sealed.size - IV_BYTES), Charsets.UTF_8)
    }
}
