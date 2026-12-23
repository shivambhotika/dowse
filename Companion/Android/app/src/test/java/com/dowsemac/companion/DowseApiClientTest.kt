package com.dowsemac.companion

import org.junit.Assert.assertEquals
import org.junit.Test

class DowseApiClientTest {
    @Test
    fun friendlyErrorHidesRawConnectionDetails() {
        val raw = java.net.ConnectException("Failed to connect to /10.0.2.2:18942")
        assertEquals(DowseApiClient.UNREACHABLE_MESSAGE, DowseApiClient.friendlyError(raw))
    }

    @Test
    fun friendlyErrorPreservesServerMessage() {
        val err = CompanionException("Pairing code expired.", 401)
        assertEquals("Pairing code expired.", DowseApiClient.friendlyError(err))
    }

    @Test
    fun friendlyLocationUsesAnchorFolders() {
        assertEquals("Documents › Finance", friendlyLocation("/Users/alex/Documents/Finance/invoice.pdf"))
        assertEquals("Mac", friendlyLocation("/file.pdf"))
    }

    @Test
    fun fingerprintFormatsInGroupsOfFour() {
        assertEquals("ab12 cd34 ef56 7890", DowseApiClient.formatShortFingerprint("AB12:CD34-EF567890FFFF"))
    }

    @Test
    fun pairingLinkParserHandlesRealCompanionCoreFormat() {
        val raw = "dowse://pair?id=srv1&s=sec_abc&fp=deadbeef1234&u=https%3A%2F%2F192.168.1.4%3A7842&u=https%3A%2F%2F100.64.0.2%3A7842&name=Alex%27s+Mac"
        val parsed = PairingLinkParser.parse(raw)
        org.junit.Assert.assertNotNull(parsed)
        assertEquals("sec_abc", parsed!!.secret)
        assertEquals("deadbeef1234", parsed.fingerprint)
        assertEquals(listOf("https://192.168.1.4:7842", "https://100.64.0.2:7842"), parsed.addresses)
        assertEquals("Alex's Mac", parsed.macName)
    }

    @Test
    fun filePathsMatchesSharedFilesDirectory() {
        val xml = java.io.File("src/main/res/xml/file_paths.xml").readText()
        org.junit.Assert.assertTrue(xml.contains("path=\"shared_files/\""))
    }
}
