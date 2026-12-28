package com.quantumbox.tachyonai

import android.content.Context
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import okhttp3.FormBody
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.OkHttpClient
import okhttp3.Request
import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException
import java.security.GeneralSecurityException
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Base64
import java.util.concurrent.TimeUnit

data class Tenant(val id: String, val name: String)
data class Login(val tenants: List<Tenant>, val selected: Tenant)
class AuthExpired : Exception("再度ログインしてください")

private const val CLIENT = "4101nun74fvfusnlsanc00urke"

private class Credentials(val access: String, val refresh: String?, val expiresAt: Long) {
    fun encode(tenant: String) = JSONObject()
        .put("access", access).put("refresh", refresh)
        .put("expiresAt", expiresAt).put("tenant", tenant).toString()
}

class Auth internal constructor(
    private val vault: AuthVault,
    private val oauth: String,
    private val api: String,
    private val main: CoroutineDispatcher
) {
    constructor(context: Context) : this(
        KeystoreVault(context.applicationContext),
        "https://auth-pool.n1.tachy.one/oauth2",
        "https://api.n1.tachy.one",
        Dispatchers.Main
    )

    private val client = OkHttpClient.Builder().followRedirects(false).retryOnConnectionFailure(false)
        .callTimeout(20, TimeUnit.SECONDS).build()
    private val mutex = Mutex()
    private class SignedIn(val tokens: Credentials, val login: Login)
    private var account: SignedIn? = null
    private var generation = 0L

    suspend fun login(openBrowser: (String) -> Unit): Login = withContext(Dispatchers.IO) {
        val attempt = mutex.withLock { ++generation }
        val random = SecureRandom()
        val encoder = Base64.getUrlEncoder().withoutPadding()
        fun nonce(size: Int) = encoder.encodeToString(ByteArray(size).also(random::nextBytes))
        val state = nonce(16)
        val verifier = nonce(32)
        val challenge = MessageDigest.getInstance("SHA-256").digest(verifier.encodeToByteArray())
        val form = AuthCallback.listen().use { server ->
            val redirect = "http://localhost:${server.localPort}/callback"
            val url = "$oauth/authorize".toHttpUrl().newBuilder()
                .addQueryParameter("response_type", "code")
                .addQueryParameter("client_id", CLIENT)
                .addQueryParameter("redirect_uri", redirect)
                .addQueryParameter("scope", "openid profile email aws.cognito.signin.user.admin")
                .addQueryParameter("state", state)
                .addQueryParameter("code_challenge", encoder.encodeToString(challenge))
                .addQueryParameter("code_challenge_method", "S256")
                .build()
            withContext(main) { openBrowser(url.toString()) }
            val code = AuthCallback.await(server, state)
            FormBody.Builder().add("grant_type", "authorization_code")
                .add("code", code).add("redirect_uri", redirect).add("code_verifier", verifier)
        }
        val tokens = exchange(form)
        val login = tenants(tokens, null)
        mutex.withLock {
            if (generation != attempt) throw CancellationException()
            save(tokens, login)
        }
    }

    suspend fun restore(): Login? = withContext(Dispatchers.IO) {
        mutex.withLock {
            val saved = try {
                vault.read()
            } catch (_: GeneralSecurityException) {
                vault.write(null)
                null
            } ?: return@withLock null
            val json = JSONObject(saved)
            val tokens = Credentials(
                json.getString("access"), json.opt("refresh") as? String, json.getLong("expiresAt")
            )
            try {
                val current = fresh(tokens)
                save(current, tenants(current, json.getString("tenant")))
            } catch (_: AuthExpired) {
                clear()
                null
            }
        }
    }

    suspend fun select(tenant: Tenant) = withContext(Dispatchers.IO) {
        mutex.withLock {
            val current = account ?: throw AuthExpired()
            require(tenant in current.login.tenants)
            save(current.tokens, current.login.copy(selected = tenant))
            generation += 1
        }
    }

    suspend fun token(): String = withContext(Dispatchers.IO) {
        mutex.withLock {
            val current = account ?: throw AuthExpired()
            try {
                val tokens = fresh(current.tokens)
                if (tokens !== current.tokens) save(tokens, current.login)
                tokens.access
            } catch (expired: AuthExpired) {
                clear()
                throw expired
            }
        }
    }

    suspend fun logout() = withContext(Dispatchers.IO) { mutex.withLock { clear() } }

    private fun clear() {
        generation++
        account = null
        vault.write(null)
    }

    private suspend fun save(tokens: Credentials, login: Login): Login {
        currentCoroutineContext().ensureActive()
        vault.write(tokens.encode(login.selected.id))
        account = SignedIn(tokens, login)
        return login
    }

    private fun fresh(previous: Credentials): Credentials {
        if (previous.expiresAt > System.currentTimeMillis() + 60_000) return previous
        val refresh = previous.refresh ?: throw AuthExpired()
        return exchange(
            FormBody.Builder().add("grant_type", "refresh_token").add("refresh_token", refresh),
            refresh
        )
    }

    private fun exchange(form: FormBody.Builder, previousRefresh: String? = null): Credentials {
        val request = Request.Builder().url("$oauth/token")
            .post(form.add("client_id", CLIENT).build()).build()
        client.newCall(request).execute().use { response ->
            if (response.code == 400 || response.code == 401) throw AuthExpired()
            if (!response.isSuccessful) throw IOException("ログインできませんでした")
            val json = JSONObject(response.body!!.string())
            return Credentials(
                json.getString("access_token"),
                json.opt("refresh_token") as? String ?: previousRefresh,
                System.currentTimeMillis() + 1000 * json.getLong("expires_in")
            )
        }
    }

    private fun tenants(tokens: Credentials, selected: String?): Login {
        val request = Request.Builder().url("$api/v1/auth/operators/by-user")
            .header("Authorization", "Bearer ${tokens.access}").build()
        val rows = client.newCall(request).execute().use { response ->
            if (response.code == 401) throw AuthExpired()
            if (!response.isSuccessful) throw IOException("テナントを取得できませんでした")
            JSONArray(response.body!!.string())
        }
        val tenants = (0 until rows.length()).mapNotNull { i ->
            val row = rows.getJSONObject(i)
            val id = (row.opt("id") as? String)?.takeIf { it.isNotBlank() } ?: return@mapNotNull null
            val name = row.opt("name") as? String ?: row.opt("operator_name") as? String
            Tenant(id, name?.takeIf { it.isNotBlank() } ?: id)
        }
        if (tenants.isEmpty()) throw IOException("利用できるテナントがありません")
        return Login(tenants, tenants.find { it.id == selected } ?: tenants.first())
    }
}
