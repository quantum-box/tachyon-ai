package com.quantumbox.tachyonai

import kotlinx.coroutines.*
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okio.Buffer
import okio.ByteString
import okio.ByteString.Companion.decodeHex
import okio.ByteString.Companion.toByteString
import org.json.JSONObject
import java.io.IOException
import java.util.Base64

data class RemoteLink(val host: String, val key: ByteArray, val secret: ByteArray) {
    override fun toString() = "RemoteLink(host=$host)"

    companion object {
        private const val PREFIX = "tachyon-ai://pi-remote?"

        fun parse(text: String): RemoteLink {
            val link = text.trim()
            require(link.startsWith(PREFIX) && link.length <= 512)
            val items = link.removePrefix(PREFIX).split('&')
            require(items.size == 4 && items.all { '=' in it })
            val values = items.associate { it.substringBefore('=') to it.substringAfter('=') }
            require(values.keys == setOf("v", "host", "key", "secret"))
            require(values["v"] == "1")
            val host = values.getValue("host")
            require(host.matches(Regex("rh_[a-z0-9]{26}")))
            val key = values.getValue("key")
            require(key.matches(Regex("[0-9a-f]{64}")) && key.any { it != '0' })
            val encoded = values.getValue("secret").removeSuffix("=")
            require(encoded.matches(Regex("[A-Za-z0-9_-]{43}")))
            val secret = Base64.getUrlDecoder().decode(encoded)
            require(Base64.getUrlEncoder().withoutPadding().encodeToString(secret) == encoded)
            return RemoteLink(host, key.decodeHex().toByteArray(), secret)
        }
    }
}

internal class RemoteFraming {
    private val buffered = Buffer()

    fun join(chunk: ByteArray): ByteArray? {
        require(chunk.size in 1..(MAX_CHUNK + 1))
        val flag = chunk[0].toInt()
        require(flag == 0 || (flag == 1 && chunk.size > 1))
        require(buffered.size + chunk.size - 1 <= MAX_MESSAGE)
        buffered.write(chunk, 1, chunk.size - 1)
        return if (flag == 0) buffered.readByteArray() else null
    }

    companion object {
        const val MAX_FRAME = 65_535
        const val MAX_MESSAGE = 8 * 1024 * 1024
        private const val MAX_CHUNK = 65_000

        fun split(message: ByteArray): Sequence<ByteArray> = sequence {
            require(message.size <= MAX_MESSAGE)
            var offset = 0
            do {
                val end = minOf(message.size, offset + MAX_CHUNK)
                val chunk = ByteArray(1 + end - offset)
                if (end < message.size) chunk[0] = 1
                message.copyInto(chunk, 1, offset, end)
                yield(chunk)
                offset = end
            } while (offset < message.size)
        }
    }
}

private sealed interface Frame {
    class Text(val value: String) : Frame
    class Binary(val value: ByteString) : Frame
}

private class Relay : WebSocketListener() {
    // One maximum-size message can arrive while the UI is still processing its predecessor.
    private val queue = Channel<Frame>(160)
    @Volatile private var heard = System.nanoTime()

    private fun accept(socket: WebSocket, size: Int, frame: Frame) {
        heard = System.nanoTime()
        if (size > RemoteFraming.MAX_FRAME || !queue.trySend(frame).isSuccess) {
            queue.close(IOException("コンピュータからのデータが大きすぎます。"))
            socket.cancel()
        }
    }

    override fun onMessage(webSocket: WebSocket, text: String) =
        accept(webSocket, text.encodeToByteArray().size, Frame.Text(text))

    override fun onMessage(webSocket: WebSocket, bytes: ByteString) =
        accept(webSocket, bytes.size, Frame.Binary(bytes))

    override fun onClosing(webSocket: WebSocket, code: Int, reason: String) {
        queue.close(IOException("コンピュータとの接続が終了しました。"))
        webSocket.close(1000, null)
    }

    override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
        queue.close(IOException("コンピュータに接続できませんでした。"))
    }

    fun cancel() = queue.cancel()

    suspend fun expectReady() {
        val greeting = queue.receive() as? Frame.Text ?: throw IOException()
        require(JSONObject(greeting.value).getString("type") == "ready")
    }

    suspend fun next(): ByteArray {
        while (true) {
            val frame = queue.receive()
            if (frame is Frame.Binary) return frame.value.toByteArray()
        }
    }

    suspend fun heartbeat(socket: WebSocket) {
        while (true) {
            delay(25_000)
            if (System.nanoTime() - heard >= 60_000_000_000L || !socket.send("ping")) {
                queue.close(IOException("コンピュータからの返事がありません。"))
                socket.cancel()
                return
            }
        }
    }
}

class RemoteWire private constructor(
    private val socket: WebSocket,
    private val relay: Relay,
    private val noise: RemoteNoise,
) {
    val digits = noise.digits
    internal val hash = noise.hash
    private val writer = Mutex()
    private val reader = Mutex()
    private val ping = CoroutineScope(Dispatchers.IO).launch { relay.heartbeat(socket) }

    suspend fun send(message: JSONObject) = writer.withLock {
        guarded {
            val bytes = message.toString().encodeToByteArray()
            for (chunk in RemoteFraming.split(bytes)) {
                currentCoroutineContext().ensureActive()
                sendFrame(socket, noise.sending.seal(chunk))
            }
        }
    }

    suspend fun receive(): JSONObject = reader.withLock {
        guarded {
            val framing = RemoteFraming()
            var bytes: ByteArray?
            do {
                bytes = framing.join(noise.receiving.open(relay.next()))
            } while (bytes == null)
            JSONObject(bytes.decodeToString(throwOnInvalidSequence = true))
        }
    }

    private suspend fun <T> guarded(work: suspend () -> T): T {
        try {
            return withContext(Dispatchers.IO) { work() }
        } catch (failure: Exception) {
            // Losing even one frame invalidates the connection's counter sequence.
            close()
            throw failure
        }
    }

    fun close() {
        ping.cancel()
        relay.cancel()
        socket.cancel()
    }

    companion object {
        private const val ENDPOINT = "wss://tachyon-realtime.txcloud.app/v1/realtime/channels/connect"
        private val client = OkHttpClient.Builder()
            .followRedirects(false)
            .retryOnConnectionFailure(false)
            .build()

        fun newPrivateKey() = RemoteNoise.newPrivateKey()
        fun publicKey(privateKey: ByteArray) = RemoteNoise.publicKey(privateKey).toByteString().hex()

        private fun sendFrame(socket: WebSocket, bytes: ByteArray) {
            if (!socket.send(bytes.toByteString())) throw IOException("コンピュータに送信できませんでした。")
        }

        suspend fun open(
            ticket: String,
            privateKey: ByteArray,
            macKey: ByteArray,
            pairingSecret: ByteArray? = null,
            /** Comes without a QR code, and commits to this number. */
            joining: ByteArray? = null,
        ): RemoteWire {
            val introduction = JSONObject().put("label", "Android")
            if (joining != null) introduction.put("commit", RemoteJoin.commitment(joining).toByteString().hex())
            val request = Request.Builder().url(ENDPOINT).header("x-realtime-ticket", ticket).build()
            val relay = Relay()
            val socket = client.newWebSocket(request, relay)
            try {
                val noise = withTimeout(20_000) {
                    withContext(Dispatchers.IO) {
                        relay.expectReady()
                        RemoteNoise.handshake(
                            privateKey, macKey, if (joining == null) pairingSecret else ByteArray(32),
                            { sendFrame(socket, it) }, relay::next,
                            introduction = introduction.toString().encodeToByteArray(),
                            firstPayload = if (joining == null) byteArrayOf() else RemoteJoin.greeting,
                            greeted = { said ->
                                // An older pi-remote says nothing here.
                                require(joining == null || JSONObject(said.decodeToString()).opt("join") == 1)
                            },
                        )
                    }
                }
                return RemoteWire(socket, relay, noise)
            } catch (failure: Exception) {
                relay.cancel()
                socket.cancel()
                if (failure is TimeoutCancellationException) throw IOException("コンピュータとの接続がタイムアウトしました。")
                throw failure
            }
        }
    }
}
