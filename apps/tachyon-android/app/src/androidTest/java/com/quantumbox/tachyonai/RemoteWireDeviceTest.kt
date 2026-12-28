package com.quantumbox.tachyonai

import kotlinx.coroutines.runBlocking
import okio.ByteString.Companion.decodeHex
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class RemoteWireDeviceTest {
    // PiRemoteNoise.swift fixtures. Phone and Mac static keys repeat 1 and 2,
    // ephemeral keys repeat 3 and 4, and the pairing secret repeats 5.
    private fun fixed(value: Byte) = ByteArray(32) { value }
    private val mac = "ce8d3ad1ccb633ec7b70c17814a5c76ecd029685050d344745ba05870e587d59".decodeHex()

    @Test fun confirmsAndReadsTheSwiftPairingVerdict() = runBlocking {
        assertEquals(32, RemoteWire.newPrivateKey().size)
        assertEquals("a4e09292b651c278b9772c569f5fa9bb13d906b46ab68c9df9dc2b4409f8a209", RemoteWire.publicKey(fixed(1)))
        val handshake = "ac01b2209e86354fb853237b5de0f4fab13c7fcbf433a61c019369617fecf10b" +
            "bf9b5fc689c59c49a5ba82f99bbd09ea850d5dd361c269336bed0833f998c7a2" +
            "b2fdbd0820810aab74a8880eaf3e7d6ac8787cacc8711ad17521e4f49ab5d5a8"
        val phone = RemoteNoise.handshake(
            privateKey = fixed(1), macKey = mac.toByteArray(), pairingSecret = fixed(5),
            send = {}, receive = { handshake.decodeHex().toByteArray() },
            introduction = """{"label":"Android"}""".encodeToByteArray(), ephemeral = fixed(3),
        )
        assertEquals("778701", phone.digits)
        val frame = "d1b0b0666197307194f3cf20b52bbc27eec00d0f184e1c574302b46035be19e775cbf9a79d232c0d19743a77694353fd"
        val payload = RemoteFraming().join(phone.receiving.open(frame.decodeHex().toByteArray()))
        val verdict = JSONObject(requireNotNull(payload).decodeToString())
        assertEquals("paired", verdict.getString("type"))
        assertEquals("Mac", verdict.getString("label"))
    }

    @Test fun readsTheSwiftHelloAfterReconnect() = runBlocking {
        val handshake = "ac01b2209e86354fb853237b5de0f4fab13c7fcbf433a61c019369617fecf10be9e3b9afa8de61f55e5a2333ae7c91ab"
        val phone = RemoteNoise.handshake(
            privateKey = fixed(1), macKey = mac.toByteArray(), pairingSecret = null,
            send = {}, receive = { handshake.decodeHex().toByteArray() },
            introduction = byteArrayOf(), ephemeral = fixed(3),
        )
        assertEquals("049447", phone.digits)
        val frame = "1e5a7cf135a4f7275de26fd77facee1062f0b11bfe01c7aa3cb5972ba1374d4c35"
        val payload = RemoteFraming().join(phone.receiving.open(frame.decodeHex().toByteArray()))
        assertEquals("""{"type":"hello"}""", requireNotNull(payload).decodeToString())
    }
}
