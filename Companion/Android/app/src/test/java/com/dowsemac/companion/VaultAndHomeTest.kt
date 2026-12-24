package com.dowsemac.companion

import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.time.LocalDate
import javax.crypto.KeyGenerator
import kotlin.random.Random

class VaultAndHomeTest {
    @get:Rule val temp = TemporaryFolder()
    private val key = KeyGenerator.getInstance("AES").apply { init(256) }.generateKey()

    private fun store() = VaultStore(File(temp.root, "vault")) { key }
    private fun paper(bytes: ByteArray) = temp.newFile().apply { writeBytes(bytes) }

    @Test
    fun savedPaperOpensWithTheSameBytesAfterRestart() {
        val bytes = Random(7).nextBytes(100_001)
        store().save(paper(bytes), "f1", "My passport.pdf", "id_proof")
        val again = store()
        val item = again.list().single()
        assertEquals("My passport.pdf", item.fileName)
        assertArrayEquals(bytes, again.openCopy(item, temp.root).readBytes())
    }

    @Test
    fun nothingReadableIsLeftInTheVaultFolder() {
        store().save(paper("SECRET-CONTENT".toByteArray()), "f1", "My passport.pdf", "id_proof")
        File(temp.root, "vault").listFiles()!!.forEach {
            val raw = it.readBytes().toString(Charsets.ISO_8859_1)
            assertFalse(raw.contains("SECRET-CONTENT"))
            assertFalse(raw.contains("passport"))
            assertFalse(it.name.contains("passport"))
        }
    }

    @Test
    fun savingAgainReplacesAndRemovingCleansUp() {
        val vault = store()
        vault.save(paper(byteArrayOf(1)), "f1", "a.pdf", "travel")
        vault.save(paper(byteArrayOf(2, 3)), "f1", "a.pdf", "travel")
        vault.save(paper(byteArrayOf(4)), "f2", "b.pdf", "other")
        assertEquals(2, vault.list().size)
        assertArrayEquals(byteArrayOf(2, 3), vault.openCopy(vault.list().first { it.fileID == "f1" }, temp.root).readBytes())
        vault.list().forEach(vault::remove)
        assertEquals(listOf("papers"), File(temp.root, "vault").list()!!.toList())
        assertTrue(vault.list().isEmpty())
    }

    @Test
    fun damagedPaperIsNeverShown() {
        val vault = store()
        vault.save(paper(ByteArray(500) { 9 }), "f1", "a.pdf", "other")
        val item = vault.list().single()
        val stored = File(temp.root, "vault/${item.storedName}")
        stored.writeBytes(stored.readBytes().also { it[100] = (it[100] + 1).toByte() })
        assertTrue(runCatching { vault.openCopy(item, temp.root) }.isFailure)
        assertTrue(File(temp.root, "shared_files/vault").list()!!.isEmpty())
    }

    @Test
    fun openedCopiesAreCleared() {
        val vault = store()
        vault.save(paper(byteArrayOf(1)), "f1", "../../a.pdf", "other")
        val copy = vault.openCopy(vault.list().single(), temp.root)
        assertEquals(File(temp.root, "shared_files/vault"), copy.parentFile)
        VaultStore.clearOpened(temp.root)
        assertFalse(copy.exists())
    }

    @Test
    fun datesReadLikeWords() {
        val today = LocalDate.of(2026, 12, 24)
        val expected = mapOf(
            "2026-12-20" to "4 days late", "2026-12-23" to "1 day late", "2026-12-24" to "Today",
            "2026-12-25" to "Tomorrow", "2027-01-05" to "12 days", "2027-06-24" to "6 months", "2031-12-24" to "5 years"
        )
        expected.forEach { (date, words) -> assertEquals(words, DueWords.countdown(date, today)) }
        assertNull(DueWords.countdown("soon", today))
    }

    @Test
    fun papersGetTheRightGroup() {
        assertEquals(PaperKind.Id, PaperKind.of("other", "My Passport.pdf"))
        assertEquals(PaperKind.Bank, PaperKind.of("bank_doc", "statement.pdf"))
        assertEquals(PaperKind.Recovery, PaperKind.of("credentials", "codes.txt"))
        assertEquals(PaperKind.Other, PaperKind.of("resume", "cv.pdf"))
    }

    @Test
    fun duplicateFileIDsCollapseToOneRow() {
        val json = org.json.JSONObject(
            """
            {
              "files": [
                {"fileID": "dup-1", "fileName": "passport.pdf", "path": "/a/passport.pdf", "ext": "pdf", "category": "id_proof"},
                {"fileID": "dup-1", "fileName": "passport.pdf", "path": "/a/passport.pdf", "ext": "pdf", "category": "id_proof"},
                {"fileID": "uniq-2", "fileName": "license.pdf", "path": "/a/license.pdf", "ext": "pdf", "category": "id_proof"}
              ]
            }
            """.trimIndent()
        )
        val parsed = DowseApiClient().parseFileRows(json, "files")
        assertEquals(listOf("dup-1", "uniq-2"), parsed.map { it.fileID })
    }
}
