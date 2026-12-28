package com.quantumbox.tachyonai

import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okio.buffer
import okio.source
import java.io.IOException
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.SocketTimeoutException
import java.util.concurrent.TimeUnit

internal object AuthCallback {
    fun listen(): ServerSocket {
        val loopback = InetAddress.getByName("127.0.0.1")
        for (port in 42813..42815) {
            try {
                return ServerSocket(port, 4, loopback)
            } catch (_: IOException) {
                continue
            }
        }
        throw IOException("ログイン用のポートを開けませんでした")
    }

    suspend fun await(server: ServerSocket, state: String): String {
        val start = System.nanoTime()
        server.soTimeout = 250
        while (System.nanoTime() - start < TimeUnit.MINUTES.toNanos(5)) {
            currentCoroutineContext().ensureActive()
            val socket = try {
                server.accept()
            } catch (_: SocketTimeoutException) {
                continue
            }
            socket.use {
                val code = try {
                    receive(it, state)
                } catch (_: IOException) {
                    null
                }
                if (code != null) {
                    if (code.isEmpty()) throw IOException("ログインが許可されませんでした")
                    return code
                }
            }
        }
        throw IOException("ログインがタイムアウトしました")
    }

    private fun receive(socket: Socket, state: String): String? {
        socket.soTimeout = 1000
        val input = socket.source().buffer()
        input.timeout().deadline(1, TimeUnit.SECONDS)
        val request = input.readUtf8LineStrict(8192)
        var remaining = 16384L
        while (remaining > 0) {
            val header = input.readUtf8LineStrict(remaining)
            if (header.isEmpty()) break
            remaining -= header.length + 2
        }
        val target = request.removePrefix("GET ").substringBefore(' ')
        val url = "http://localhost$target".toHttpUrlOrNull()
        val code = when {
            !request.startsWith("GET /callback?") || url == null -> null
            url.queryParameterValues("state") != listOf(state) -> null
            url.queryParameter("error") != null -> ""
            else -> url.queryParameterValues("code").singleOrNull()
        }
        val status = if (code == null) "400 Bad Request" else "200 OK"
        val message = if (code.isNullOrEmpty()) "ログインできませんでした。" else "認証を受け付けました。"
        val reply = "HTTP/1.1 $status\r\nContent-Type: text/plain; charset=utf-8\r\n" +
            "Cache-Control: no-store\r\nConnection: close\r\n\r\n" +
            "${message}ブラウザを閉じて Tachyon AI に戻ってください。"
        socket.getOutputStream().write(reply.encodeToByteArray())
        return code
    }
}
