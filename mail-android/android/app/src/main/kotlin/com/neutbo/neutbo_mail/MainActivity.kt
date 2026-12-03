package com.neutbo.neutbo_mail

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.provider.OpenableColumns
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.AtomicFile
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.security.KeyStore
import java.util.concurrent.Executors
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

class MainActivity : FlutterActivity() {
    private val files = Executors.newSingleThreadExecutor()
    private var pendingDocument: Document? = null
    private val vault by lazy { MailVault(File(noBackupFilesDir, "mail-vault")) }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.neutbo.mail/device")
            .setMethodCallHandler(::handle)
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "read" -> background(result) { vault.read(slot(call)) }
                "write" -> background(result) {
                    vault.write(slot(call), requireNotNull(call.argument<ByteArray>("bytes")))
                }
                "remove" -> background(result) { vault.remove(slot(call)) }
                "openBrowser" -> {
                    val uri = Uri.parse(requireNotNull(call.argument<String>("url")))
                    require(uri.scheme == "https" && !uri.host.isNullOrBlank() && uri.userInfo == null)
                    startActivity(Intent(Intent.ACTION_VIEW, uri).addCategory(Intent.CATEGORY_BROWSABLE))
                    result.success(null)
                }
                "pickDocument" -> {
                    val limit = requireNotNull(call.argument<Int>("limit"))
                    require(limit in 1..MAX_DOCUMENT_BYTES)
                    requestDocument(
                        Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE)
                            .setType("*/*"),
                        Document(PICK, result, slot(call), limit)
                    )
                }
                "saveDocument" -> {
                    val bytes = requireNotNull(call.argument<ByteArray>("bytes"))
                    val name = requireNotNull(call.argument<String>("name"))
                    require(bytes.size <= MAX_DOCUMENT_BYTES && name.isNotBlank() && name.length <= 360)
                    requestDocument(
                        Intent(Intent.ACTION_CREATE_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE)
                            .setType("application/octet-stream").putExtra(Intent.EXTRA_TITLE, name),
                        Document(SAVE, result, payload = bytes)
                    )
                }
                else -> result.notImplemented()
            }
        } catch (_: Exception) {
            pendingDocument = pendingDocument?.takeUnless { it.result === result }
            result.error("device_error", "无法打开系统浏览器或文件选择器。", null)
        }
    }

    private fun slot(call: MethodCall): String {
        val value = requireNotNull(call.argument<String>("slot"))
        require(Regex("^[a-f0-9]{64}$").matches(value))
        return value
    }

    private fun requestDocument(intent: Intent, job: Document) {
        check(pendingDocument == null)
        pendingDocument = job
        @Suppress("DEPRECATION")
        startActivityForResult(intent, job.requestCode)
    }

    @Deprecated("Receives the Android Storage Access Framework selection.")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        val job = pendingDocument ?: return
        if (requestCode != job.requestCode) return
        pendingDocument = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null || uri.scheme != "content") {
            job.result.success(null)
            return
        }

        background(job.result) {
            if (requestCode == PICK) {
                importDocument(uri, requireNotNull(job.slot), job.limit)
            } else {
                val stream = contentResolver.openOutputStream(uri, "wt")
                    ?: throw IOException("Destination could not be opened")
                stream.use { it.write(requireNotNull(job.payload)) }
                true
            }
        }
    }

    private fun importDocument(uri: Uri, slot: String, limit: Int): Map<String, Any> {
        val metadata = contentResolver.query(
            uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE),
            null, null, null
        )?.use { cursor ->
            if (cursor.moveToFirst()) cursor.getString(0) to cursor.getLong(1) else null
        }
        val name = metadata?.first ?: "附件"
        if ((metadata?.second ?: 0) > limit) throw DocumentTooLarge()

        val input = contentResolver.openInputStream(uri) ?: throw IOException("Document unavailable")
        val bytes = input.use { stream ->
            val output = ByteArrayOutputStream()
            val buffer = ByteArray(32 * 1024)
            while (true) {
                val count = stream.read(buffer)
                if (count == -1) break
                if (output.size() + count > limit) throw DocumentTooLarge()
                output.write(buffer, 0, count)
            }
            output.toByteArray()
        }
        if (bytes.isEmpty()) throw IOException("Empty document")
        vault.write(slot, bytes)
        return mapOf(
            "name" to name.take(400),
            "type" to (contentResolver.getType(uri) ?: "application/octet-stream"),
            "size" to bytes.size
        )
    }

    private fun background(result: MethodChannel.Result, task: () -> Any?) {
        files.execute {
            try {
                val value = task().let { if (it == Unit) null else it }
                runOnUiThread { result.success(value) }
            } catch (_: DocumentTooLarge) {
                runOnUiThread { result.error("attachment_limit", "文件超过当前邮件的附件上限。", null) }
            } catch (_: Exception) {
                runOnUiThread { result.error("storage_error", "无法读取文件或保存本机数据。", null) }
            }
        }
    }

    override fun onDestroy() {
        pendingDocument?.result?.success(null)
        pendingDocument = null
        files.shutdown()
        super.onDestroy()
    }

    private data class Document(
        val requestCode: Int,
        val result: MethodChannel.Result,
        val slot: String? = null,
        val limit: Int = 0,
        val payload: ByteArray? = null
    )

    private class DocumentTooLarge : IOException()

    companion object {
        private const val PICK = 9720
        private const val SAVE = 9721
        private const val MAX_DOCUMENT_BYTES = 18 * 1024 * 1024
    }
}

private class MailVault(private val directory: File) {
    private val key by lazy {
        val keyStore = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (keyStore.getKey(KEY_NAME, null) as? SecretKey) ?: KeyGenerator
            .getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
            .apply {
                init(KeyGenParameterSpec.Builder(
                    KEY_NAME, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
                ).setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                    .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                    .setKeySize(256)
                    .build())
            }.generateKey()
    }

    private fun file(slot: String) = AtomicFile(File(directory, slot))

    fun read(slot: String): ByteArray? {
        val input = try {
            file(slot).openRead()
        } catch (_: java.io.FileNotFoundException) {
            return null
        }
        val data = input.use {
            if (it.channel.size() !in (1 + IV_BYTES + TAG_BYTES).toLong()..(MAX_ITEM_BYTES + 32).toLong()) {
                throw IOException("Invalid stored length")
            }
            it.readBytes()
        }
        if (data[0] != VERSION) throw IOException("Invalid stored format")
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(TAG_BYTES * 8, data, 1, IV_BYTES))
        cipher.updateAAD(slot.toByteArray(Charsets.US_ASCII))
        return cipher.doFinal(data, 1 + IV_BYTES, data.size - 1 - IV_BYTES)
    }

    fun write(slot: String, bytes: ByteArray) {
        require(bytes.size <= MAX_ITEM_BYTES)
        if (!directory.isDirectory && !directory.mkdirs()) throw IOException("Storage unavailable")
        val file = file(slot)
        val total = directory.listFiles()?.sumOf { it.length() } ?: throw IOException("Storage unavailable")
        if (total - file.baseFile.length() + bytes.size + 32 > MAX_VAULT_BYTES) {
            throw IOException("Storage limit reached")
        }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key)
        check(cipher.iv.size == IV_BYTES)
        cipher.updateAAD(slot.toByteArray(Charsets.US_ASCII))
        val encrypted = cipher.doFinal(bytes)
        val output = file.startWrite()
        try {
            output.write(VERSION.toInt())
            output.write(cipher.iv)
            output.write(encrypted)
            file.finishWrite(output)
        } catch (error: Exception) {
            file.failWrite(output)
            throw error
        }
    }

    fun remove(slot: String) {
        val file = file(slot)
        file.delete()
        if (file.baseFile.exists()) throw IOException("Stored data could not be removed")
    }

    companion object {
        private const val KEY_NAME = "neutbo.mail.vault.v1"
        private const val VERSION: Byte = 1
        private const val IV_BYTES = 12
        private const val TAG_BYTES = 16
        private const val MAX_ITEM_BYTES = 18 * 1024 * 1024
        private const val MAX_VAULT_BYTES = 256L * 1024 * 1024
    }
}
