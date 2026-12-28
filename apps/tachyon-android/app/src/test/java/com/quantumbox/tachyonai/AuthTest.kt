package com.quantumbox.tachyonai

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.IOException
import java.net.ServerSocket
import java.net.Socket
import java.security.MessageDigest
import java.util.Base64

class AuthTest {
    private val server = MockWebServer().apply { start() }
    private val vault = object : AuthVault {
        private var saved: String? = null
        override fun read() = saved
        override fun write(value: String?) { saved = value }
    }

    private fun auth() = Auth(
        vault, server.url("/oauth2").toString(), server.url("/").toString().trimEnd('/'), Dispatchers.IO
    )

    @After fun close() = server.shutdown()

    private fun callback(port: Int, target: String): String {
        return Socket("127.0.0.1", port).use {
            it.soTimeout = 3000
            it.getOutputStream().write("GET $target HTTP/1.1\r\nHost: localhost:$port\r\n\r\n".toByteArray())
            it.getInputStream().bufferedReader().readLine()
        }
    }

    @Test fun browserLoginValidatesStateAndSendsTheMatchingVerifier() = runBlocking {
        val auth = auth()
        server.enqueue(MockResponse().setBody("""{"access_token":"first","expires_in":3600,"refresh_token":"refresh"}"""))
        val tenants = """[{"id":"a","name":"A"},{"id":"b","operator_name":"B"}]"""
        server.enqueue(MockResponse().setBody(tenants))
        var challenge: String? = null
        val login = withTimeout(8000) {
            auth.login { url ->
                val query = url.toHttpUrl()
                assertEquals("S256", query.queryParameter("code_challenge_method"))
                challenge = query.queryParameter("code_challenge")
                val state = requireNotNull(query.queryParameter("state"))
                val redirect = requireNotNull(query.queryParameter("redirect_uri")).toHttpUrl()
                assertEquals("localhost", redirect.host)
                assertTrue(redirect.port in 42813..42815)
                launch(Dispatchers.IO) {
                    assertTrue(callback(redirect.port, "/callback?state=other&code=fake").contains("400"))
                    assertTrue(callback(redirect.port, "/wrong?state=$state&code=fake").contains("400"))
                    assertTrue(callback(redirect.port, "/callback?state=$state&code=ok").contains("200"))
                }
            }
        }
        val token = server.takeRequest()
        assertEquals("/oauth2/token", token.path)
        val fields = "http://localhost/?${token.body.readUtf8()}".toHttpUrl()
        assertEquals("ok", fields.queryParameter("code"))
        val verifier = requireNotNull(fields.queryParameter("code_verifier"))
        val digest = MessageDigest.getInstance("SHA-256").digest(verifier.encodeToByteArray())
        assertEquals(challenge, Base64.getUrlEncoder().withoutPadding().encodeToString(digest))
        val operators = server.takeRequest()
        assertEquals("/v1/auth/operators/by-user", operators.path)
        assertEquals("Bearer first", operators.getHeader("Authorization"))
        assertEquals(Tenant("a", "A"), login.selected)
        auth.select(login.tenants.last())
        server.enqueue(MockResponse().setBody(tenants))
        val restored = auth()
        assertEquals(Tenant("b", "B"), restored.restore()?.selected)
        restored.logout()
        assertNull(auth().restore())
        assertTrue(runCatching { restored.token() }.exceptionOrNull() is AuthExpired)
    }

    @Test fun refreshKeepsTheOriginalRefreshTokenUntilRejected() = runBlocking {
        vault.write("""{"access":"old","refresh":"original","expiresAt":0,"tenant":"a"}""")
        server.enqueue(MockResponse().setBody("""{"access_token":"new","expires_in":20}"""))
        server.enqueue(MockResponse().setBody("""[{"id":"a"}]"""))
        val auth = auth()
        assertEquals(Tenant("a", "a"), auth.restore()?.selected)
        assertTrue(server.takeRequest().body.readUtf8().contains("refresh_token=original"))
        assertEquals("Bearer new", server.takeRequest().getHeader("Authorization"))
        server.enqueue(MockResponse().setResponseCode(503))
        assertTrue(runCatching { auth.token() }.exceptionOrNull() is IOException)
        assertNotNull(vault.read())
        assertTrue(server.takeRequest().body.readUtf8().contains("refresh_token=original"))
        server.enqueue(MockResponse().setResponseCode(400))
        assertTrue(runCatching { auth.token() }.exceptionOrNull() is AuthExpired)
        assertNull(vault.read())
    }

    @Test fun cancellingLoginClosesTheListener() = runBlocking {
        val opened = kotlinx.coroutines.CompletableDeferred<Int>()
        val login = async(Dispatchers.IO) {
            auth().login {
                opened.complete(requireNotNull(it.toHttpUrl().queryParameter("redirect_uri")).toHttpUrl().port)
            }
        }
        val port = withTimeout(3000) { opened.await() }
        withTimeout(3000) { login.cancelAndJoin() }
        ServerSocket(port, 1, java.net.InetAddress.getByName("127.0.0.1")).close()
        assertNull(vault.read())
    }
}
