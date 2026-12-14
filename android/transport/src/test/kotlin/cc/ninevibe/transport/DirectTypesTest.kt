package cc.ninevibe.transport

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class DirectTypesTest {
    @Test fun whichAddressesAreTheSameNetwork() {
        for ((local, remote) in listOf("192.168.1.9" to "192.168.1.102", "10.0.0.1" to "10.9.9.9", "172.16.0.1" to "172.31.2.2", "fe80::1%wlan0" to "fe80::2",
            "2001:db8:1:2::5" to "2001:db8:1:2:aaaa::6", "fd00::1" to "fd00::2")) {
            assertEquals(remote, DirectPath.SameNetwork, DirectPath.between(local, remote))
        }
        for ((local, remote) in listOf("10.0.0.1" to "203.0.113.5", "192.168.1.9" to "172.32.0.1", "2001:db8:1:2::5" to "2001:db8:1:3::5", "" to "",
            "10.0.0.1" to "256.1.1.1", "10.0.0.1" to "example.com")) {
            assertEquals(remote, DirectPath.Internet, DirectPath.between(local, remote))
        }
    }

    @Test fun anIdTheComputerAccepts() {
        val id = DirectIds.fresh()
        assertTrue(id, DirectIds.isValid(id))
        assertNotEquals(id, DirectIds.fresh())
        assertFalse(DirectIds.isValid("short"))
        assertFalse(DirectIds.isValid("x".repeat(65)))
        assertFalse(DirectIds.isValid("has space in it"))
    }

    @Test fun theHostsServerInfoSaysWhatItCanDo() {
        assertEquals(HostServerInfo(true, false), HostServerInfo.parse(listOf(JSONObject("""{"caps":{"direct":1}}"""))))
        assertEquals(HostServerInfo(true, true), HostServerInfo.parse(listOf(JSONObject("""{"caps":{"direct":1,"punch":1}}"""))))
        assertEquals(HostServerInfo(false, false, version = "1"), HostServerInfo.parse(listOf(JSONObject("""{"version":"1"}"""))))
        assertEquals(HostServerInfo(false, false), HostServerInfo.parse(listOf(JSONObject("""{"caps":{"direct":true,"punch":2}}"""))))
        assertNull(HostServerInfo.parse(emptyList()))
        assertNull(HostServerInfo.parse(listOf("text")))
    }

    @Test fun aConnectionKeepsTheLatestServerInfo() = kotlinx.coroutines.runBlocking {
        val wire = AdmittingWire(direct = false)
        val c = HostConnection(HostEndpoint(java.net.URI("http://127.0.0.1:1")), DeviceIdentity("d", "d:p"), Credentials("sk-abcdefgh-abcdefgh", "x"), wire)
        assertNull(c.lastServerInfo)
        c.open(1000)
        assertEquals(HostServerInfo(false, false, version = "1"), c.lastServerInfo)
        wire.host("serverInfo", AdmittingWire.info(true, punch = true))
        assertEquals(HostServerInfo(true, true, version = "1"), c.lastServerInfo)
    }

    @Test fun lostPacketsAreCountedByTheNumbersOfTheRecords() {
        fun record(number: Long, type: Int = 23): ByteArray {
            val value = (1L shl 48) or number
            return byteArrayOf(type.toByte(), 0xfe.toByte(), 0xfd.toByte()) + ByteArray(8) { (value shr ((7 - it) * 8)).toByte() } + byteArrayOf(0, 3, 1, 2, 3)
        }
        val counter = RecordCounter()
        assertNull(counter.take())
        counter.add(record(5))
        counter.add(record(9, type = 22))                       // the handshake
        counter.add(record(7) + record(6))                      // two in one packet, and late
        counter.add(record(10))
        counter.add(byteArrayOf(23, 0xfe.toByte()))             // too short
        var counts = counter.take()
        assertEquals(RecordCounter.Counts(4, 2), counts)
        assertNull(counter.take())
        counter.add(record(9))                                  // was counted as lost
        counter.add(record(12))
        assertEquals(RecordCounter.Counts(1, 1), counter.take())
        // Forged: the largest numbers there are, also as the last one before the count is taken.
        counter.add(byteArrayOf(23) + ByteArray(12) { 0xff.toByte() })
        assertEquals(1, counter.take()?.received)
        counter.add(byteArrayOf(23, 0xfe.toByte(), 0xfd.toByte()) + ByteArray(8) { 0xff.toByte() } + byteArrayOf(0, 0) + record(20) + record(22))
        counts = counter.take()
        assertEquals("the count goes on with the real ones", RecordCounter.Counts(2, 1), counts)
    }

    @Test fun aNetworkWithAnotherPortPerDestinationIsRecognised() {
        fun seen(vararg candidates: String) = PublicAddresses("10.1.1.1").also { s -> candidates.forEach(s::add) }
        fun public(address: String, port: Int, own: String) =
            "candidate:842163049 1 udp 1677729535 $address $port typ srflx raddr ${own.substringBefore(':')} rport ${own.substringAfter(':')} generation 0 ufrag x network-id 1"
        val host = "candidate:1 1 udp 2122260223 10.1.1.1 5000 typ host generation 0"
        assertFalse(seen(host, public("198.51.100.1", 6000, "10.1.1.1:5000")).isHard)
        assertFalse("two networks of the device", seen(public("198.51.100.1", 6000, "10.1.1.1:5000"), public("198.51.100.2", 6001, "192.168.1.1:5001")).isHard)
        val hard = seen(public("198.51.100.1", 6000, "10.1.1.1:5000"), public("198.51.100.1", 6007, "10.1.1.1:5000"))
        assertTrue(hard.isHard)
        assertEquals(listOf("198.51.100.1"), hard.addresses)
        assertEquals(listOf(6000, 6007), hard.ports)
        val other = PublicAddresses("10.1.1.1").also { s -> listOf(public("198.51.100.9", 6000, "10.9.9.9:5000"), public("198.51.100.9", 6007, "10.9.9.9:5000")).forEach(s::add) }
        assertEquals("the phone network behind a phone that is on Wi-Fi", PublicAddresses("10.1.1.1"), other)
        assertEquals("only IPv4 needs this", PublicAddresses("10.1.1.1"), seen(public("2001:db8::1", 6000, "10.1.1.1:1")))
        val copy = hard.copy()
        assertEquals(hard, copy)
        copy.add(public("198.51.100.1", 6009, "10.1.1.1:5000"))
        assertNotEquals("a copy is its own", hard, copy)
        assertNotNull(PublicAddresses.defaultOwn())
    }
}
