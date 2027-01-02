package com.quantumbox.tachyonai

import android.content.Context
import kotlinx.coroutines.*
import okio.ByteString.Companion.decodeHex
import okio.ByteString.Companion.toByteString
import org.json.JSONArray
import org.json.JSONObject
import java.security.MessageDigest
import java.util.Base64

private const val HOSTS = "v1/ai/remote-hosts"

/** [joinable]: another phone of this account uses it, and can let this one in. */
internal data class MacHost(val id: String, val name: String, val paired: Boolean, val joinable: Boolean = false)

internal interface MacPeer {
    suspend fun send(message: JSONObject)
    suspend fun receive(): JSONObject
    fun close()
}

internal interface Macs {
    val enabled: Boolean get() = true
    suspend fun hosts(): List<MacHost>
    suspend fun pair(link: RemoteLink, confirm: (String) -> Unit)
    /** Asks the phones that are paired with the computer to let this one in, without its QR code. */
    suspend fun join(host: String, confirm: (String) -> Unit) { throw ApiError("QR コードで登録してください。") }
    suspend fun remove(host: String)
    suspend fun connect(host: String): MacPeer
    /** Hands a message to the work of a Bot. The server starts nothing twice for the same [request]. */
    suspend fun continueWork(job: String, text: String, request: String)
}

private class Pairing(val mac: ByteArray, val phone: ByteArray) {
    val key get() = RemoteWire.publicKey(phone)
    fun json() = JSONObject()
        .put("mac", Base64.getEncoder().encodeToString(mac))
        .put("phone", Base64.getEncoder().encodeToString(phone))
}

internal fun accountPartition(api: TenantApi, token: String): String {
    val claims = JSONObject(Base64.getUrlDecoder().decode(token.split('.')[1]).decodeToString())
    val issuer = (claims.opt("iss") as? String)?.takeIf { it.isNotBlank() } ?: throw AuthExpired()
    val subject = (claims.opt("sub") as? String)?.takeIf { it.isNotBlank() } ?: throw AuthExpired()
    val scope = JSONArray(listOf(issuer, subject, api.base.toString(), api.tenantId)).toString()
    return MessageDigest.getInstance("SHA-256").digest(scope.toByteArray()).joinToString("") { "%02x".format(it) }
}

/** Waits until a paired phone agreed to the digits that [confirm] shows. */
internal suspend fun answerToJoin(
    hash: ByteArray, number: ByteArray, send: suspend (JSONObject) -> Unit, receive: suspend () -> JSONObject,
    confirm: (String) -> Unit,
) {
    val first = receive()
    if (first.opt("type") == "refused") throw ApiError(
        "ほかの端末からの依頼を待っているか、失敗が続いたため休んでいます。10分ほど待つか、QR コードで登録してください。")
    require(first.getString("type") == "join")
    val computer = first.getString("number").also { require(it.matches(Regex("[0-9a-f]{64}"))) }.decodeHex().toByteArray()
    send(JSONObject().put("number", number.toByteString().hex()))
    confirm(RemoteJoin.digits(hash, number, computer))
    while (true) {
        when (receive().getString("type")) {
            "paired" -> return
            "refused" -> throw ApiError("つなぎ済みの端末で断られたか、3分のうちに許可されませんでした。")
            // A second number would let it try for other digits.
            "join" -> throw IllegalStateException()
        }
    }
}

internal class MacRegistry(
    private val api: TenantApi,
    private val storage: (String) -> AuthVault,
) : Macs {
    constructor(app: Context, api: TenantApi) : this(api, { KeystoreVault(app, "mac_$it") })
    override var enabled = false
        private set
    private var partition: String? = null

    private suspend fun vault(): AuthVault {
        val scope = accountPartition(api, api.bearer())
        if (partition != null && partition != scope) throw AuthExpired()
        partition = scope
        return storage(scope)
    }

    private suspend fun stored(host: String): Pairing? {
        val store = vault()
        return withContext(Dispatchers.IO) {
            val value = JSONObject(store.read() ?: "{}").optJSONObject(host) ?: return@withContext null
            Pairing(Base64.getDecoder().decode(value.getString("mac")), Base64.getDecoder().decode(value.getString("phone")))
        }
    }

    private suspend fun store(host: String, pairing: Pairing?) {
        val store = vault()
        withContext(Dispatchers.IO) {
            val all = JSONObject(store.read() ?: "{}")
            if (pairing == null) all.remove(host) else all.put(host, pairing.json())
            store.write(if (all.length() == 0) null else all.toString())
        }
    }

    private suspend fun list(): List<JSONObject> {
        val data = api.request(HOSTS)
        enabled = data.opt("enabled") == true
        return data.objects("hosts")
    }

    /** Only a start: the digits on both phones decide whether it is the computer's. */
    private fun JSONObject.key() = (opt("public_key") as? String)
        ?.takeIf { it.matches(Regex("[0-9a-f]{64}")) }?.decodeHex()?.toByteArray()

    private fun JSONObject.client(key: String) = objects("clients").find { it.opt("public_key") == key }

    override suspend fun hosts() = list().map { row ->
        val id = row.getString("id")
        val known = stored(id)?.let { row.client(it.key) != null } == true
        MacHost(id, row.getString("label"), known, !known && row.objects("clients").isNotEmpty() && row.key() != null)
    }.filter { enabled || it.paired }

    private suspend fun ticket(host: String, key: String?): String {
        if (!enabled) throw ApiError("この会社ではコンピュータの遠隔操作が無効です。")
        val params = JSONObject().put("action", "ticket").put("host_id", host)
            .put("role", if (key == null) "pairing" else "client").put("public_key", key)
        return api.request(HOSTS, params).getJSONObject("ticket").getString("ticket").also { require(it.isNotBlank()) }
    }

    private suspend fun unregister(host: String, key: String) {
        val client = list().find { it.opt("id") == host }?.client(key) ?: return
        api.request(HOSTS, JSONObject().put("action", "unpair").put("host_id", host).put("client_id", client.getString("id")))
    }

    override suspend fun pair(link: RemoteLink, confirm: (String) -> Unit) {
        require(list().any { it.opt("id") == link.host })
        val next = Pairing(link.key, RemoteWire.newPrivateKey())
        val wire = RemoteWire.open(ticket(link.host, null), next.phone, next.mac, link.secret)
        register(link.host, next, wire) {
            confirm(wire.digits)
            while (true) {
                when (wire.receive().getString("type")) {
                    "paired" -> break
                    "refused" -> throw ApiError("コンピュータで登録が拒否されました。")
                }
            }
        }
    }

    override suspend fun join(host: String, confirm: (String) -> Unit) {
        val mac = list().find { it.opt("id") == host }?.key() ?: throw ApiError("QR コードで登録してください。")
        val next = Pairing(mac, RemoteWire.newPrivateKey())
        val number = RemoteJoin.number()
        val ticket = ticket(host, null)
        val wire = try {
            RemoteWire.open(ticket, next.phone, next.mac, joining = number)
        } catch (e: Exception) {
            currentCoroutineContext().ensureActive()
            throw ApiError("コンピュータにつながりませんでした。電源が入っているか確かめてください。" +
                "pi-remote が 0.9.8 より古いときは、更新するか QR コードで登録してください。")
        }
        register(host, next, wire) { answerToJoin(wire.hash, number, wire::send, wire::receive, confirm) }
    }

    /** Keeps the keys once [agreed] returns, which waits for the owner. */
    private suspend fun register(host: String, next: Pairing, wire: RemoteWire, agreed: suspend () -> Unit) {
        try {
            val previous = stored(host)
            withTimeout(300_000) { agreed() }
            currentCoroutineContext().ensureActive()
            try {
                store(host, next)
            } catch (e: Exception) {
                if (e !is CancellationException) runCatching { unregister(host, next.key) }
                throw e
            }
            if (previous != null) unregister(host, previous.key)
        } finally {
            wire.close()
        }
    }

    override suspend fun continueWork(job: String, text: String, request: String) {
        api.request("v1/ai/bot-work/$job/messages", JSONObject().put("message", text).put("request_id", request))
    }

    override suspend fun remove(host: String) {
        val pairing = stored(host) ?: return
        unregister(host, pairing.key)
        store(host, null)
    }

    override suspend fun connect(host: String): MacPeer {
        val keys = stored(host) ?: throw ApiError("コンピュータを再登録してください。")
        val wire = RemoteWire.open(ticket(host, keys.key), keys.phone, keys.mac)
        return object : MacPeer {
            override suspend fun send(message: JSONObject) { wire.send(message) }
            override suspend fun receive() = wire.receive()
            override fun close() { wire.close() }
        }
    }
}
