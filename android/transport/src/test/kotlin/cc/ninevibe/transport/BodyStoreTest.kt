package cc.ninevibe.transport

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Base64

/** The bodies a page's script records for its requests: bounded, one-time, expiring. */
class BodyStoreTest {
    private val id1 = "a1b2c3d4e5f60718"
    private val id2 = "ffffffffffffffffffff"
    private fun b64(s: String) = Base64.getEncoder().encodeToString(s.toByteArray())
    private class Clock { var t = 1_000L; val now: () -> Long = { t } }

    @Test fun aBodyIsTakenOnceWithItsType() {
        val s = BodyStore()
        assertTrue(s.put(id1, "application/json", b64("{\"a\":1}")))
        val body = s.take(id1)!!
        assertArrayEquals("{\"a\":1}".toByteArray(), body.bytes); assertEquals("application/json", body.contentType)
        assertNull("spent", s.take(id1))
        assertEquals(0, s.size); assertEquals(0, s.totalBytes)
    }

    @Test fun anUnknownIdGivesNothing() { assertNull(BodyStore().take(id1)) }

    @Test fun anIdMustHaveTheFixedShape() {
        val s = BodyStore()
        for (bad in listOf("", "short", "has space 1234567890ab", "x".repeat(65), "abc-def_ghi123456", "id/../../etc12345", "ünïcödé1234567890", "a".repeat(15))) {
            assertFalse(bad, s.put(bad, "", b64("x")))
        }
        assertTrue(s.put("a".repeat(16), "", b64("x"))); assertTrue(s.put("Z".repeat(64), "", b64("x")))
    }

    @Test fun anIdCannotBeUsedTwiceAndTheFirstBodyStays() {
        val s = BodyStore()
        assertTrue(s.put(id1, "t1", b64("first")))
        assertFalse(s.put(id1, "t2", b64("second")))
        assertEquals("first", String(s.take(id1)!!.bytes))
    }

    @Test fun anEmptyBodyIsAValidRecord() {
        val s = BodyStore()
        assertTrue(s.put(id1, "", ""))
        assertEquals(0, s.take(id1)!!.bytes.size)
    }

    @Test fun aBodyOverTheLimitIsRefusedAndOneAtTheLimitIsKept() {
        val s = BodyStore(maxBodyBytes = 10)
        assertFalse(s.put(id1, "", b64("x".repeat(11))))
        assertTrue(s.put(id1, "", b64("x".repeat(10))))
        assertFalse("a huge string is refused before it is decoded", BodyStore().put(id2, "", "A".repeat(2 * 1024 * 1024)))
        assertEquals(1024 * 1024, BodyStore.MAX_BODY_BYTES)
    }

    @Test fun textThatIsNoBase64IsRefused() {
        val s = BodyStore()
        assertFalse(s.put(id1, "", "***")); assertFalse(s.put(id1, "", "not base64 at all!")); assertEquals(0, s.size)
    }

    @Test fun anEntryNobodyTookExpiresAndFreesItsBytes() {
        val c = Clock(); val s = BodyStore(c.now, ttlMillis = 100)
        assertTrue(s.put(id1, "", b64("hello")))
        c.t += 99; assertEquals(5, s.totalBytes)
        c.t += 1
        assertEquals(0, s.size); assertEquals(0, s.totalBytes); assertNull(s.take(id1))
        // The space is free again, and the id can be used again.
        assertTrue(s.put(id1, "", b64("again")))
    }

    @Test fun expiryIsCheckedOnTakeToo() {
        val c = Clock(); val s = BodyStore(c.now, ttlMillis = 50)
        s.put(id1, "", b64("x")); c.t += 51
        assertNull(s.take(id1))
    }

    @Test fun theStoreIsBoundedByCountAndByBytes() {
        val s = BodyStore(maxEntries = 3, maxTotalBytes = 10, maxBodyBytes = 6)
        assertTrue(s.put(id1, "", b64("123456")))
        assertFalse("over the total", s.put(id2, "", b64("12345")))
        assertTrue(s.put(id2, "", b64("1234")))
        assertEquals(10, s.totalBytes)
        s.take(id1)
        assertTrue(s.put("c".repeat(16), "", b64("1"))); assertTrue(s.put("d".repeat(16), "", b64("")))
        assertFalse("over the count", s.put("e".repeat(16), "", b64("")))
        assertEquals(3, s.size)
    }

    @Test fun theTypeIsCutAndCleaned() {
        val s = BodyStore()
        s.put(id1, "text/plain\r\nX-Evil: 1\u0000" + "a".repeat(400), b64("x"))
        val t = s.take(id1)!!.contentType
        assertFalse(t.contains('\r') || t.contains('\n') || t.contains('\u0000'))
        assertTrue(t.length <= BodyStore.MAX_TYPE_CHARS)
    }

    @Test fun clearForgetsEverything() {
        val s = BodyStore(); s.put(id1, "", b64("x")); s.clear()
        assertEquals(0, s.size); assertNull(s.take(id1))
    }

    @Test fun manyThreadsCannotTakeOneBodyTwice() {
        val s = BodyStore(); s.put(id1, "", b64("x"))
        val got = java.util.concurrent.atomic.AtomicInteger()
        val ts = (1..16).map { Thread { if (s.take(id1) != null) got.incrementAndGet() } }
        ts.forEach { it.start() }; ts.forEach { it.join() }
        assertEquals(1, got.get())
    }

    @Test fun theIdIsTakenOutOfAPath() {
        val key = PortBodyShim.PARAM
        assertEquals(id1 to "/login", BodyStore.stripId("/login?$key=$id1"))
        assertEquals(id1 to "/login?next=1", BodyStore.stripId("/login?next=1&$key=$id1"))
        assertEquals(id1 to "/login?next=1", BodyStore.stripId("/login?$key=$id1&next=1"))
        assertEquals(id1 to "/a?x=1&y=2", BodyStore.stripId("/a?x=1&$key=$id1&y=2"))
        assertEquals("" to "/a", BodyStore.stripId("/a?$key"))
        assertEquals("a path without it is left exactly as it was", null to "/a?x=1&", BodyStore.stripId("/a?x=1&"))
        assertEquals(null to "/a?", BodyStore.stripId("/a?"))
        assertEquals(null to "/a/b", BodyStore.stripId("/a/b"))
        assertEquals("a parameter that only starts like it stays", null to "/a?${key}x=1", BodyStore.stripId("/a?${key}x=1"))
        assertEquals("the page never sees a second one either", id1 to "/a", BodyStore.stripId("/a?$key=$id1&$key=$id2"))
    }
}

/** The check in front of the page's one bridge method. */
class PortBodyGateTest {
    private val id = "a1b2c3d4e5f60718"
    private val data = Base64.getEncoder().encodeToString("x".toByteArray())

    @Test fun nothingIsRecordedBeforeAPageOfThePortIsOpen() {
        val store = BodyStore(); val gate = PortBodyGate(store, { TEST_SCOPE }) { 3000 }
        assertFalse(gate.put(id, "", data)); assertEquals(0, store.size)
    }

    @Test fun aPageOfTheOpenPortMayRecord() {
        val store = BodyStore(); val gate = PortBodyGate(store, { TEST_SCOPE }) { 3000 }
        gate.onUrl("https://port-3000.testscope1.9vibe.invalid/a?b=1")
        assertTrue(gate.put(id, "", data)); assertEquals(1, store.size)
    }

    @Test fun anyOtherAddressClosesTheDoor() {
        val store = BodyStore(); val gate = PortBodyGate(store, { TEST_SCOPE }) { 3000 }
        for (url in listOf(null, "", "about:blank", "https://example.com/", "https://port-5173.testscope1.9vibe.invalid/", "http://port-3000.testscope1.9vibe.invalid/", "https://port-3000.testscope1.9vibe.invalid@evil.com/", "javascript:1")) {
            gate.onUrl("https://port-3000.testscope1.9vibe.invalid/"); gate.onUrl(url)
            assertFalse(url ?: "null", gate.put(id, "", data))
        }
        assertEquals(0, store.size)
    }

    @Test fun theOpenPortIsReadWhenTheAddressIsReported() {
        var open = 3000
        val gate = PortBodyGate(BodyStore(), { TEST_SCOPE }) { open }
        gate.onUrl("https://port-3000.testscope1.9vibe.invalid/"); open = 5173
        gate.onUrl("https://port-3000.testscope1.9vibe.invalid/")
        assertFalse(gate.put(id, "", data))
        gate.onUrl("https://port-5173.testscope1.9vibe.invalid/")
        assertTrue(gate.put(id, "", data))
    }

    @Test fun theStoreLimitsStillApplyBehindTheDoor() {
        val gate = PortBodyGate(BodyStore(maxBodyBytes = 1), { TEST_SCOPE }) { 3000 }
        gate.onUrl("https://port-3000.testscope1.9vibe.invalid/")
        assertFalse(gate.put(id, "", Base64.getEncoder().encodeToString("xx".toByteArray())))
        assertFalse(gate.put("bad id", "", data))
    }

    @Test fun aPageOfAnotherScopeCannotRecord() {
        var scope = TEST_SCOPE
        val gate = PortBodyGate(BodyStore(), { scope }) { 3000 }
        gate.onUrl("https://port-3000.otherscope0123.9vibe.invalid/")
        assertFalse(gate.put(id, "", data))
        gate.onUrl("https://port-3000.$TEST_SCOPE.9vibe.invalid/")
        assertTrue(gate.put(id, "", data))
        scope = "freshscope0123456"                       // another port was opened: the page that was open is a page that was left
        gate.onUrl("https://port-3000.$TEST_SCOPE.9vibe.invalid/")
        assertFalse(gate.put("b".repeat(16), "", data))
    }
}
