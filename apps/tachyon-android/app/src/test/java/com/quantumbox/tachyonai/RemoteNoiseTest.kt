package com.quantumbox.tachyonai

import kotlinx.coroutines.runBlocking
import okio.ByteString.Companion.decodeHex
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.io.File

class RemoteNoiseTest {
    private val vectors = JSONArray(File("../../tachyon/Tests/TachyonAITests/noise-vectors.json").readText())
    private fun JSONObject.bytes(key: String) = getString(key).decodeHex().toByteArray()

    private suspend fun handshake(vector: JSONObject, wrongMac: Boolean = false): RemoteNoise {
        val messages = vector.getJSONArray("messages")
        val mac = RemoteNoise.publicKey(vector.bytes("resp_static"))
        if (wrongMac) mac[0] = (mac[0].toInt() xor 1).toByte()
        val pairing = vector.optJSONArray("init_psks")?.getString(0)?.decodeHex()?.toByteArray()
        var sent = 0
        val state = RemoteNoise.handshake(
            privateKey = vector.bytes("init_static"),
            macKey = mac,
            pairingSecret = pairing,
            send = { bytes ->
                if (wrongMac && sent > 0) fail("Sent the phone identity to an unverified Mac")
                assertArrayEquals(messages.getJSONObject(sent * 2).bytes("ciphertext"), bytes)
                sent++
            },
            receive = { messages.getJSONObject(1).bytes("ciphertext") },
            introduction = messages.getJSONObject(2).bytes("payload"),
            ephemeral = vector.bytes("init_ephemeral"),
            prologue = vector.bytes("init_prologue"),
            firstPayload = messages.getJSONObject(0).bytes("payload"),
        )
        assertEquals(if (pairing != null) 2 else 1, sent)
        assertArrayEquals(vector.bytes("handshake_hash"), state.hash)
        return state
    }

    @Test fun usesTheSamePairingAndReconnectVectorsAsIOS() = runBlocking {
        assertEquals(2, vectors.length())
        for (i in 0 until vectors.length()) {
            val vector = vectors.getJSONObject(i)
            val state = handshake(vector)
            val messages = vector.getJSONArray("messages")
            for (j in (if (vector.has("init_psks")) 3 else 2) until messages.length()) {
                val message = messages.getJSONObject(j)
                val plain = message.bytes("payload")
                val sealed = message.bytes("ciphertext")
                if (j % 2 == 0) assertArrayEquals(sealed, state.sending.seal(plain))
                else assertArrayEquals(plain, state.receiving.open(sealed))
            }
        }
    }

    @Test fun pairingChecksMacBeforeSendingIdentity() = runBlocking {
        val error = runCatching { handshake(vectors.getJSONObject(1), wrongMac = true) }.exceptionOrNull()
        assertTrue(error is IllegalArgumentException)
    }

    @Test fun aRepeatedFrameIsNotAcceptedTwice() = runBlocking {
        val vector = vectors.getJSONObject(0)
        val state = handshake(vector)
        val frame = vector.getJSONArray("messages").getJSONObject(3).bytes("ciphertext")
        state.receiving.open(frame)
        assertTrue(runCatching { state.receiving.open(frame) }.isFailure)
    }

    @Test fun joiningShowsTheNumberOnlyAfterTheComputersAndOnlyOnce() = runBlocking {
        fun part(byte: Int) = ByteArray(32) { byte.toByte() }
        fun says(text: String) = JSONObject(text)
        val hex = "03".repeat(32)
        val sent = mutableListOf<JSONObject>()
        var shown: String? = null
        suspend fun run(vararg messages: JSONObject) {
            val left = messages.toMutableList()
            sent.clear()
            shown = null
            answerToJoin(part(1), part(2), { sent += it }, { left.removeAt(0) }) { shown = it }
        }
        // The example of pi-remote's PROTOCOL.md.
        run(says("""{"type":"join","number":"$hex"}"""), says("""{"type":"paired"}"""))
        assertEquals("895252", shown)
        assertEquals("02".repeat(32), sent.single().getString("number"))

        assertTrue(runCatching { run(says("""{"type":"refused","reason":"busy"}""")) }.exceptionOrNull() is ApiError)
        assertTrue(runCatching { run(says("""{"type":"paired"}""")) }.isFailure)
        assertTrue(sent.isEmpty())
        val join = says("""{"type":"join","number":"$hex"}""")
        assertTrue(runCatching { run(join, join) }.isFailure)
        assertTrue(runCatching { run(join, says("""{"type":"refused"}""")) }.exceptionOrNull() is ApiError)
    }
}
