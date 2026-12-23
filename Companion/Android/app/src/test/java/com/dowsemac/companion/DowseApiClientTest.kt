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
}
