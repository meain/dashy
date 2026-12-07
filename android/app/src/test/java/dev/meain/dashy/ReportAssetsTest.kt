package dev.meain.dashy

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ReportAssetsTest {
    @Test fun relativeRefsBecomeRequestsOnTheReportHost() {
        assertEquals("img/a.png", reportAssetRef("${REPORT_BASE}img/a.png"))
        assertEquals("img/a%20b.png", reportAssetRef("${REPORT_BASE}img/a%20b.png?v=2#x"))
        assertEquals("style.css", reportAssetRef("https://report.dashy.invalid/r/./style.css"))
    }

    @Test fun climbingOutOrOtherHostsGetNothing() {
        assertNull(reportAssetRef("https://report.dashy.invalid/r/../etc/passwd"))
        assertNull(reportAssetRef("https://report.dashy.invalid/x.png"))
        assertNull(reportAssetRef("https://report.dashy.invalid/r/"))
        assertNull(reportAssetRef("https://example.com/r/a.png"))
        assertNull(reportAssetRef("http://report.dashy.invalid/r/a.png"))
        assertNull(reportAssetRef("https://example.com/r/a.png#@report.dashy.invalid"))
        assertNull(reportAssetRef("not a url"))
        assertTrue(isReportUrl("https://report.dashy.invalid/x"))
        assertFalse(isReportUrl("https://example.com/"))
    }

    @Test fun cacheDropsTheOldestOverTheLimit() {
        val c = AssetCache(maxBytes = 10)
        c.put("a", AssetCache.Entry("x", ByteArray(6)))
        c.put("b", AssetCache.Entry("x", ByteArray(6)))
        assertNull(c.get("a"))
        assertEquals(6, c.get("b")!!.bytes.size)
        c.put("big", AssetCache.Entry("x", ByteArray(11)))
        assertNull(c.get("big"))
        assertEquals(6L, c.size())
    }
}
