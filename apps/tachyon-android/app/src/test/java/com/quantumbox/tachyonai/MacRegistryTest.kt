package com.quantumbox.tachyonai

import java.util.Base64
import kotlinx.coroutines.runBlocking
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class MacRegistryTest {
    private fun token(subject: String) = "test." + Base64.getUrlEncoder().encodeToString(
        """{"sub":"$subject","iss":"test"}""".toByteArray()) + ".test"

    @Test fun registrationsArePartitionedByUserAndTenant() {
        val api = TenantApi("one", { token("alice") })
        val other = TenantApi("two", { token("alice") })
        assertNotEquals(accountPartition(api, token("alice")), accountPartition(api, token("bob")))
        assertNotEquals(accountPartition(api, token("alice")), accountPartition(other, token("alice")))
    }

    @Test fun disabledTenantCanOnlyRemoveItsOwnDevice() = runBlocking {
        MockWebServer().use { server ->
            val phone = RemoteWire.newPrivateKey()
            val key = RemoteWire.publicKey(phone)
            val b64 = Base64.getEncoder().encodeToString(phone)
            val vault = object : AuthVault {
                var stored: String? = """{"mac":{"phone":"$b64","mac":"$b64"}}"""
                override fun read() = stored
                override fun write(value: String?) { stored = value }
            }
            val response = """{"enabled":false,"hosts":[{"id":"mac","label":"Home","clients":[
              {"id":"other","public_key":"other"},{"id":"mine","public_key":"$key"}]}]}"""
            repeat(2) { server.enqueue(MockResponse().setBody(response)) }
            server.enqueue(MockResponse().setBody("{}"))
            val macs = MacRegistry(TenantApi("one", { token("alice") }, server.url("/"))) { vault }
            assertTrue(macs.hosts().single().paired)
            assertFalse(macs.enabled)
            assertTrue(runCatching { macs.connect("mac") }.exceptionOrNull() is ApiError)
            macs.remove("mac")
            assertNull(vault.read())
            assertEquals(3, server.requestCount)
            repeat(2) { assertEquals("GET", server.takeRequest().method) }
            val body = JSONObject(server.takeRequest().body.readUtf8())
            assertEquals("unpair", body.getString("action"))
            assertEquals("mine", body.getString("client_id"))
        }
    }
}
