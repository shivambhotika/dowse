package com.dowsemac.companion

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.io.File
import java.net.URL
import java.net.URLEncoder
import java.security.MessageDigest
import java.security.SecureRandom
import java.security.cert.CertificateException
import java.security.cert.X509Certificate
import javax.net.ssl.HttpsURLConnection
import javax.net.ssl.SSLContext
import javax.net.ssl.TrustManager
import javax.net.ssl.X509TrustManager

data class SearchHit(
    val fileID: String,
    val fileName: String,
    val path: String,
    val ext: String,
    val snippet: String,
    val pageNumber: Int?,
    val category: String,
    val isICloudOffloaded: Boolean
) {
    val categoryLabel: String?
        get() = when (category) {
            "id_proof" -> "ID Proof"
            "tax_return" -> "Tax"
            "bank_doc" -> "Bank"
            "invoice_receipt" -> "Receipt"
            "resume" -> "Resume"
            "contract" -> "Contract"
            "credentials" -> "Credentials"
            "travel" -> "Travel"
            "design_book" -> "Book"
            else -> null
        }
}

data class AskSourceItem(
    val index: Int,
    val fileName: String,
    val path: String,
    val pageNumber: Int?,
    val passage: String
)

data class AskAnswer(
    val outcome: String,
    val text: String,
    val sources: List<AskSourceItem>,
    val closestFiles: List<String> = emptyList(),
    val latencyMs: Int = 0
)

data class ComingUpItem(
    val fileID: String,
    val fileName: String,
    val kind: String,
    val date: String
)

class CompanionException(message: String, val code: Int = 0) : Exception(message)

/**
 * Pinned HTTPS client for Dowse's local companion server (`dowse-server`).
 * Zero cloud, SHA-256 certificate pinning, Authorization header only (never `?token=` in URLs).
 */
class DowseApiClient(
    var serverUrl: String = "",
    var token: String? = null,
    var pinnedFingerprint: String? = null
) {
    private fun baseUrl(): String {
        val raw = serverUrl.trim().trimEnd('/')
        if (raw.isEmpty()) return ""
        return if (raw.contains("://")) raw else "https://$raw"
    }

    private fun sha256Hex(cert: X509Certificate): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(cert.encoded)
        return digest.joinToString("") { "%02x".format(it) }
    }

    private fun makePinnedSSLContext(expectedFp: String): SSLContext {
        val normalized = expectedFp.lowercase().filter { it.isDigit() || it in 'a'..'f' }
        val tm = arrayOf<TrustManager>(object : X509TrustManager {
            override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?) {}
            override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) {
                val leaf = chain?.firstOrNull() ?: throw CertificateException("No server certificate")
                val actual = sha256Hex(leaf)
                if (actual != normalized) {
                    throw CertificateException("Certificate fingerprint mismatch")
                }
            }
            override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
        })
        return SSLContext.getInstance("TLS").apply { init(null, tm, SecureRandom()) }
    }

    private fun openPinned(urlString: String, fp: String = pinnedFingerprint.orEmpty()): HttpsURLConnection {
        if (!urlString.lowercase().startsWith("https://")) {
            throw CompanionException("Use an encrypted HTTPS address.")
        }
        val conn = URL(urlString).openConnection() as HttpsURLConnection
        conn.connectTimeout = 10_000
        conn.readTimeout = 12_000
        conn.sslSocketFactory = makePinnedSSLContext(fp).socketFactory
        conn.hostnameVerifier = javax.net.ssl.HostnameVerifier { _, _ -> true }
        return conn
    }

    /** Step 1 of manual pairing: reads ONLY the leaf certificate SHA-256 without sending a code. */
    suspend fun fetchServerFingerprint(rawAddress: String): String = withContext(Dispatchers.IO) {
        val base = rawAddress.trim().trimEnd('/').let { if (it.contains("://")) it else "https://$it" }
        if (!base.lowercase().startsWith("https://")) throw CompanionException("Use an HTTPS address.")
        var captured: String? = null
        val tm = arrayOf<TrustManager>(object : X509TrustManager {
            override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?) {}
            override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) {
                val leaf = chain?.firstOrNull() ?: throw CertificateException("No certificate")
                captured = sha256Hex(leaf)
                // Always abort handshake so no HTTP payload is ever sent unverified.
                throw CertificateException("Probe complete")
            }
            override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
        })
        val ctx = SSLContext.getInstance("TLS").apply { init(null, tm, SecureRandom()) }
        val conn = URL("$base/api/health").openConnection() as HttpsURLConnection
        conn.connectTimeout = 8_000
        conn.readTimeout = 8_000
        conn.sslSocketFactory = ctx.socketFactory
        conn.hostnameVerifier = javax.net.ssl.HostnameVerifier { _, _ -> true }
        try {
            conn.connect()
        } catch (_: Exception) {
            // Expected abort after capturing fingerprint.
        } finally {
            conn.disconnect()
        }
        serverUrl = base
        captured ?: throw CompanionException("Can't reach your Mac.")
    }

    suspend fun pairWithSecret(addresses: List<String>, secret: String, fingerprint: String): Pair<String, String> = withContext(Dispatchers.IO) {
        var lastError: Exception = CompanionException("Can't reach your Mac.")
        for (addr in addresses) {
            val base = addr.trim().trimEnd('/')
            if (!base.lowercase().startsWith("https://")) continue
            try {
                val conn = openPinned("$base/api/pair", fingerprint)
                conn.requestMethod = "POST"
                conn.setRequestProperty("Content-Type", "application/json")
                conn.doOutput = true
                val body = JSONObject().put("secret", secret).put("deviceName", android.os.Build.MODEL).put("deviceType", "android")
                conn.outputStream.use { it.write(body.toString().toByteArray()) }
                val status = conn.responseCode
                val stream = if (status in 200..299) conn.inputStream else conn.errorStream
                val text = stream?.bufferedReader()?.readText().orEmpty()
                if (status != 200) {
                    val msg = runCatching { JSONObject(text).optString("message") }.getOrNull().takeUnless { it.isNullOrBlank() } ?: "Pairing failed."
                    throw CompanionException(msg, status)
                }
                val json = JSONObject(text)
                val newToken = json.getString("token")
                val host = json.optString("host", "Mac")
                serverUrl = base
                token = newToken
                pinnedFingerprint = json.optString("fingerprint", fingerprint)
                return@withContext Pair(newToken, host)
            } catch (e: CompanionException) {
                // Stop trying other addresses when the Mac rejected the code/secret.
                if (e.code in listOf(400, 401, 403, 429)) throw e
                lastError = e
            } catch (_: Exception) {
                lastError = CompanionException(UNREACHABLE_MESSAGE)
            }
        }
        throw lastError
    }

    suspend fun recent(kind: String = "all"): List<SearchHit> = withContext(Dispatchers.IO) {
        val k = URLEncoder.encode(kind, "UTF-8")
        val conn = openPinned("${baseUrl()}/api/recent?kind=$k&limit=30")
        conn.setRequestProperty("Authorization", "Bearer ${token.orEmpty()}")
        val status = conn.responseCode
        if (status == 401) throw CompanionException("Pair with your Mac again.", 401)
        if (status >= 500) throw CompanionException("Your Mac returned an error.", status)
        val json = JSONObject(conn.inputStream.bufferedReader().readText())
        val arr = json.optJSONArray("files")
        val out = mutableListOf<SearchHit>()
        if (arr != null) {
            for (i in 0 until arr.length()) {
                val obj = arr.getJSONObject(i)
                out.add(
                    SearchHit(
                        fileID = obj.optString("fileID"),
                        fileName = obj.optString("fileName"),
                        path = obj.optString("path"),
                        ext = obj.optString("ext"),
                        snippet = "",
                        pageNumber = null,
                        category = "other",
                        isICloudOffloaded = false
                    )
                )
            }
        }
        out
    }

    suspend fun comingUp(): List<ComingUpItem> = withContext(Dispatchers.IO) {
        runCatching {
            val conn = openPinned("${baseUrl()}/api/proactive")
            conn.setRequestProperty("Authorization", "Bearer ${token.orEmpty()}")
            if (conn.responseCode != 200) return@withContext emptyList<ComingUpItem>()
            val json = JSONObject(conn.inputStream.bufferedReader().readText())
            val radar = json.optJSONArray("radar") ?: return@withContext emptyList<ComingUpItem>()
            val out = mutableListOf<ComingUpItem>()
            for (i in 0 until minOf(3, radar.length())) {
                val row = radar.getJSONObject(i)
                out.add(
                    ComingUpItem(
                        fileID = row.optString("fileID"),
                        fileName = row.optString("fileName"),
                        kind = row.optString("category", "Date"),
                        date = row.optString("printedDate", "")
                    )
                )
            }
            out
        }.getOrDefault(emptyList())
    }

    suspend fun pair(code: String, confirmedFingerprint: String? = null): Pair<String, String> = withContext(Dispatchers.IO) {
        val fp = (confirmedFingerprint ?: pinnedFingerprint).orEmpty()
        if (fp.isEmpty()) throw CompanionException("Confirm your Mac's security code first.")
        val conn = openPinned("${baseUrl()}/api/pair", fp)
        conn.requestMethod = "POST"
        conn.setRequestProperty("Content-Type", "application/json")
        conn.doOutput = true
        val body = JSONObject().put("code", code.filter(Char::isDigit)).put("deviceName", android.os.Build.MODEL).put("deviceType", "android")
        conn.outputStream.use { it.write(body.toString().toByteArray()) }
        val status = conn.responseCode
        val stream = if (status in 200..299) conn.inputStream else conn.errorStream
        val text = stream?.bufferedReader()?.readText().orEmpty()
        if (status != 200) {
            val msg = runCatching { JSONObject(text).optString("message") }.getOrNull().takeUnless { it.isNullOrBlank() } ?: "Wrong pairing code."
            throw CompanionException(msg, status)
        }
        val json = JSONObject(text)
        val newToken = json.getString("token")
        val host = json.optString("host", "Mac")
        token = newToken
        pinnedFingerprint = json.optString("fingerprint", fp)
        Pair(newToken, host)
    }

    suspend fun search(query: String, kind: String = "all"): Pair<List<SearchHit>, Int> = withContext(Dispatchers.IO) {
        val q = URLEncoder.encode(query, "UTF-8")
        val k = URLEncoder.encode(kind, "UTF-8")
        val conn = openPinned("${baseUrl()}/api/search?q=$q&kind=$k&limit=25")
        conn.setRequestProperty("Authorization", "Bearer ${token.orEmpty()}")
        val status = conn.responseCode
        if (status == 401) throw CompanionException("Pair with your Mac again.", 401)
        if (status >= 500) throw CompanionException("Your Mac returned an error.", status)
        val json = JSONObject(conn.inputStream.bufferedReader().readText())
        val latency = json.optDouble("latencyMs", 0.0).toInt()
        val arr = json.optJSONArray("results")
        val hits = mutableListOf<SearchHit>()
        if (arr != null) {
            for (i in 0 until arr.length()) {
                val obj = arr.getJSONObject(i)
                hits.add(
                    SearchHit(
                        fileID = obj.optString("fileID"),
                        fileName = obj.optString("fileName"),
                        path = obj.optString("path"),
                        ext = obj.optString("ext"),
                        snippet = obj.optString("snippet"),
                        pageNumber = if (obj.isNull("pageNumber")) null else obj.optInt("pageNumber"),
                        category = obj.optString("category", "other"),
                        isICloudOffloaded = obj.optBoolean("isICloudOffloaded", false)
                    )
                )
            }
        }
        Pair(hits, latency)
    }

    suspend fun ask(question: String): AskAnswer = withContext(Dispatchers.IO) {
        val conn = openPinned("${baseUrl()}/api/ask")
        conn.requestMethod = "POST"
        conn.setRequestProperty("Content-Type", "application/json")
        conn.setRequestProperty("Authorization", "Bearer ${token.orEmpty()}")
        conn.doOutput = true
        conn.outputStream.use { it.write(JSONObject().put("question", question).toString().toByteArray()) }
        val status = conn.responseCode
        if (status == 401) throw CompanionException("Pair with your Mac again.", 401)
        if (status >= 500) throw CompanionException("Your Mac returned an error.", status)
        val json = JSONObject(conn.inputStream.bufferedReader().readText())
        val outcome = json.optString("outcome", "abstained")
        val latency = json.optDouble("latencyMs", 0.0).toInt()
        if (outcome == "answered") {
            val sentences = json.optJSONArray("sentences")
            val text = buildString {
                if (sentences != null) {
                    for (i in 0 until sentences.length()) {
                        append(sentences.getJSONObject(i).optString("text")).append(" ")
                    }
                }
            }.trim()
            val sourcesArr = json.optJSONArray("sources")
            val sources = mutableListOf<AskSourceItem>()
            if (sourcesArr != null) {
                for (i in 0 until sourcesArr.length()) {
                    val src = sourcesArr.getJSONObject(i)
                    sources.add(
                        AskSourceItem(
                            index = src.optInt("index"),
                            fileName = src.optString("fileName"),
                            path = src.optString("path"),
                            pageNumber = if (src.isNull("pageNumber")) null else src.optInt("pageNumber"),
                            passage = src.optString("passage", "")
                        )
                    )
                }
            }
            AskAnswer(outcome, text, sources, emptyList(), latency)
        } else {
            val closestArr = json.optJSONArray("closestFiles")
            val closest = mutableListOf<String>()
            if (closestArr != null) {
                for (i in 0 until closestArr.length()) {
                    closest.add(closestArr.optString(i))
                }
            }
            AskAnswer(outcome, "I couldn't find that in your Mac's files.", emptyList(), closest, latency)
        }
    }

    /** Downloads a file using the `Authorization` header into `destDir` (for FileProvider viewing). */
    suspend fun downloadFile(fileID: String, fileName: String, destDir: File): File = withContext(Dispatchers.IO) {
        val conn = openPinned("${baseUrl()}/api/file?id=${URLEncoder.encode(fileID, "UTF-8")}")
        conn.setRequestProperty("Authorization", "Bearer ${token.orEmpty()}")
        val status = conn.responseCode
        if (status == 401) throw CompanionException("Pair with your Mac again.", 401)
        if (status == 202) throw CompanionException("This file is still downloading from iCloud on your Mac.", 202)
        if (status >= 400) throw CompanionException("This file isn't available right now.", status)
        if (!destDir.exists()) destDir.mkdirs()
        val safe = fileName.replace(Regex("[/\\\\:]"), "_").ifBlank { "file" }
        val out = File(destDir, safe)
        conn.inputStream.use { input -> out.outputStream().use { input.copyTo(it) } }
        out
    }

    companion object {
        const val UNREACHABLE_MESSAGE = "Can't reach your Mac. Make sure both devices are on the same Wi-Fi."

        fun friendlyError(e: Exception): String = when (e) {
            is CompanionException -> e.message ?: UNREACHABLE_MESSAGE
            else -> UNREACHABLE_MESSAGE
        }

        fun formatShortFingerprint(fp: String): String {
            val hex = fp.lowercase().filter { it.isDigit() || it in 'a'..'f' }.take(16)
            return hex.chunked(4).joinToString(" ")
        }
    }
}
