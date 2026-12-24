package com.dowsemac.companion

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.InputStream
import java.io.OutputStream
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

data class VaultItem(
    val fileID: String,
    val fileName: String,
    val category: String,
    val savedAt: Long,
    val storedName: String
)

/** The five groups of papers. White text passes contrast on every card colour. */
enum class PaperKind(val label: String, val color: Long) {
    Id("ID", 0xFF3B4A63),
    Bank("Bank and bills", 0xFF2F5A4A),
    Travel("Travel", 0xFF7A4030),
    Recovery("Recovery codes", 0xFF6B4F12),
    Other("Other", 0xFF4A4A50);

    companion object {
        fun of(category: String, fileName: String): PaperKind {
            val name = fileName.lowercase()
            return when {
                category == "id_proof" || "passport" in name || "aadhaar" in name -> Id
                category in setOf("bank_doc", "tax_return", "invoice_receipt") -> Bank
                category == "travel" -> Travel
                category == "credentials" || category == "recovery" -> Recovery
                else -> Other
            }
        }
    }
}

/**
 * Papers kept on this phone. Every file, and the list of names, is encrypted with a key that
 * never leaves the phone's secure hardware. [key] can be replaced in tests.
 */
class VaultStore(private val dir: File, private val key: () -> SecretKey = ::vaultKey) {
    private val manifest = File(dir, "papers")

    fun list(): List<VaultItem> {
        if (!manifest.exists()) return emptyList()
        val text = java.io.ByteArrayOutputStream()
        manifest.inputStream().use { decrypt(it, text) }
        val rows = JSONArray(text.toString("UTF-8"))
        return (0 until rows.length()).map { i ->
            val row = rows.getJSONObject(i)
            VaultItem(row.getString("fileID"), row.getString("fileName"), row.getString("category"),
                row.getLong("savedAt"), row.getString("storedName"))
        }
    }

    fun save(source: File, fileID: String, fileName: String, category: String) {
        val current = list()
        val item = VaultItem(fileID, fileName, category, System.currentTimeMillis(), java.util.UUID.randomUUID().toString())
        writeEncrypted(File(dir, item.storedName)) { out -> source.inputStream().use { encrypt(it, out) } }
        try {
            writeList(current.filter { it.fileID != fileID } + item)
        } catch (e: Exception) {
            File(dir, item.storedName).delete()
            throw e
        }
        // The new copy is safe, so the older copy of the same paper can go.
        current.filter { it.fileID == fileID }.forEach { File(dir, it.storedName).delete() }
    }

    fun remove(item: VaultItem) {
        writeList(list().filter { it.fileID != item.fileID })
        File(dir, item.storedName).delete()
    }

    fun removeAll() {
        dir.deleteRecursively()
    }

    /** Makes a readable copy so another app can show the paper. [clearOpened] removes it again. */
    fun openCopy(item: VaultItem, cacheDir: File): File {
        val folder = openedDir(cacheDir).apply { mkdirs() }
        val out = File(folder, item.fileName.replace(Regex("[/\\\\:]"), "_"))
        try {
            File(dir, item.storedName).inputStream().use { input -> out.outputStream().use { decrypt(input, it) } }
        } catch (e: Exception) {
            out.delete()
            throw e
        }
        return out
    }

    private fun writeList(items: List<VaultItem>) {
        val rows = JSONArray()
        items.forEach {
            rows.put(JSONObject().put("fileID", it.fileID).put("fileName", it.fileName)
                .put("category", it.category).put("savedAt", it.savedAt).put("storedName", it.storedName))
        }
        writeEncrypted(manifest) { out -> encrypt(rows.toString().byteInputStream(), out) }
    }

    /** Writes beside the target first, so a full disk or a crash never damages the old file. */
    private fun writeEncrypted(target: File, write: (OutputStream) -> Unit) {
        if (!dir.exists() && !dir.mkdirs()) throw java.io.IOException("No room for the Vault")
        val temp = File(dir, target.name + ".new")
        try {
            temp.outputStream().use(write)
            if (!temp.renameTo(target)) throw java.io.IOException("Could not save")
        } finally {
            temp.delete()
        }
    }

    private fun encrypt(input: InputStream, output: OutputStream) {
        val cipher = Cipher.getInstance(TRANSFORM).apply { init(Cipher.ENCRYPT_MODE, key()) }
        output.write(cipher.iv.size)
        output.write(cipher.iv)
        pump(cipher, input, output)
    }

    private fun decrypt(input: InputStream, output: OutputStream) {
        val iv = ByteArray(input.read().coerceIn(1, 32))
        java.io.DataInputStream(input).readFully(iv)
        val cipher = Cipher.getInstance(TRANSFORM).apply { init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, iv)) }
        pump(cipher, input, output)
    }

    private fun pump(cipher: Cipher, input: InputStream, output: OutputStream) {
        val buffer = ByteArray(16 * 1024)
        while (true) {
            val count = input.read(buffer)
            if (count < 0) break
            cipher.update(buffer, 0, count)?.let(output::write)
        }
        cipher.doFinal()?.let(output::write)
    }

    companion object {
        private const val TRANSFORM = "AES/GCM/NoPadding"
        private const val ALIAS = "dowse_vault_aes_gcm"

        private fun openedDir(cacheDir: File) = File(DowseApiClient.sharedFilesDir(cacheDir), "vault")

        fun clearOpened(cacheDir: File) {
            openedDir(cacheDir).deleteRecursively()
        }

        private fun vaultKey(): SecretKey {
            val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
            (store.getKey(ALIAS, null) as? SecretKey)?.let { return it }
            return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").apply {
                init(
                    KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                        .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                        .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                        .setKeySize(256)
                        .build()
                )
            }.generateKey()
        }
    }
}
