package com.quantumbox.tachyonai

import org.junit.Assert.*
import org.junit.Test

class RemoteWireTest {
    private val host = "rh_" + "a0".repeat(13)
    private val key = "0f".repeat(32)
    private val secret = "-_" + "A".repeat(41)
    private val link = "tachyon-ai://pi-remote?v=1&host=$host&key=$key&secret=$secret"

    @Test fun acceptsPastedAndScannedLinksWithOptionalPadding() {
        val links = listOf(link, "  $link=\n", "tachyon-ai://pi-remote?secret=$secret&host=$host&key=$key&v=1")
        for (text in links) {
            val parsed = RemoteLink.parse(text)
            assertEquals(host, parsed.host)
            assertArrayEquals(ByteArray(32) { 15 }, parsed.key)
            assertArrayEquals(byteArrayOf(0xfb.toByte(), 0xf0.toByte()) + ByteArray(30), parsed.secret)
            assertFalse(parsed.toString().contains(secret))
        }
    }

    @Test fun rejectsAmbiguousOrUnknownPairingLinks() {
        for (text in listOf(
            link.replace("pi-remote", "pi-remote.example.org"), link + "&host=$host",
            link.replace("v=1", "v=2"), link.replace("host=", "key="),
            link.replace(host, host.uppercase()), link.replace(key, key.uppercase()),
            link.replace(key, "0".repeat(64)), link + "#x", link + "==",
            link.replace(secret, "A".repeat(42) + "B"), link.replace(secret, "%00"),
        )) assertThrows(IllegalArgumentException::class.java) { RemoteLink.parse(text) }
    }

    @Test fun roundTripsAtEveryFramingBoundary() {
        val decoder = RemoteFraming()
        for (size in listOf(0, 1, 64_999, 65_000, 65_001, 130_000, RemoteFraming.MAX_MESSAGE)) {
            val bytes = ByteArray(size) { (it * 31).toByte() }
            val messages = RemoteFraming.split(bytes).mapNotNull {
                assertTrue(it.size + 16 <= RemoteFraming.MAX_FRAME)
                decoder.join(it)
            }
            assertArrayEquals(bytes, messages.single())
        }
    }

    @Test fun refusesInvalidFlagsAndOversizedMessages() {
        val decoder = RemoteFraming()
        for (chunk in listOf(byteArrayOf(), byteArrayOf(1), byteArrayOf(2, 1), ByteArray(65_002))) {
            assertThrows(IllegalArgumentException::class.java) { decoder.join(chunk) }
        }
        assertThrows(IllegalArgumentException::class.java) {
            RemoteFraming.split(ByteArray(RemoteFraming.MAX_MESSAGE + 1)).first()
        }
        val full = ByteArray(65_001).apply { this[0] = 1 }
        repeat(RemoteFraming.MAX_MESSAGE / 65_000) { assertNull(decoder.join(full)) }
        assertThrows(IllegalArgumentException::class.java) { decoder.join(full) }
    }
}
