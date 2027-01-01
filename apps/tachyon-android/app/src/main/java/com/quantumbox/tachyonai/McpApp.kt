package com.quantumbox.tachyonai

import android.annotation.SuppressLint
import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.net.Uri
import android.view.ViewGroup
import android.webkit.JavascriptInterface
import android.webkit.WebResourceRequest
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.*
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import java.util.Locale
import java.util.TimeZone
import java.util.UUID
import kotlinx.coroutines.*
import org.json.JSONException
import org.json.JSONObject

/** The page (MCP App) a connected service offers for one tool result. */
data class McpAppView(val id: String, val server: String, val arguments: String, val result: String) {
    /** The name without the prefix a run gives it. */
    val service get() = server.removePrefix("mp_").removePrefix("custom_")

    companion object {
        fun read(json: JSONObject?): McpAppView? {
            val id = json?.stringOrNull("app_id") ?: return null
            val server = json.stringOrNull("server_name") ?: return null
            fun field(key: String) = (json.optJSONObject(key) ?: JSONObject()).toString()
            return McpAppView(id, server, field("arguments"), field("tool_result"))
        }
    }
}

private class Refused : Exception("利用者が許可しませんでした")

/**
 * One page and what it asks for.
 *
 * The page is someone else's code. The host document runs it in a frame without an origin and
 * under a policy; this class is the only way from there to the server. What may change
 * something, and every link, waits for the person.
 */
internal class McpAppPage(
    private val view: McpAppView,
    private val scope: CoroutineScope,
    private val operate: suspend (String, JSONObject) -> JSONObject,
    private val expired: () -> Unit,
    private val suggest: (String) -> Unit,
    private val openLink: (String) -> Unit,
) {
    class Question(val text: String, val accept: String) {
        internal val answer = CompletableDeferred<Boolean>()
    }

    var html by mutableStateOf<String?>(null)
        private set
    var opening by mutableStateOf(false)
        private set
    var error by mutableStateOf<String?>(null)
        private set
    var height by mutableIntStateOf(160)
        private set
    var bordered by mutableStateOf(true)
        private set
    val questions = mutableStateListOf<Question>()
    /** Passes an answer to the host document. */
    var tell: (String) -> Unit = {}
    private var web: WebView? = null
    private val token = UUID.randomUUID().toString()

    fun open(template: String, dark: Boolean) {
        if (opening || html != null) return
        opening = true
        error = null
        scope.launch {
            try {
                val answer = operate(view.id, JSONObject().put("action", "open"))
                if (answer.stringOrNull("status") != "page") throw ApiError(BAD_RESPONSE)
                bordered = answer.optBoolean("prefers_border", true)
                html = document(template, answer, dark)
            } catch (e: CancellationException) {
                throw e
            } catch (_: AuthExpired) {
                expired()
            } catch (e: Exception) {
                error = if ((e as? ApiError)?.status == 404) "この画面は今は開けません。接続が外れたか、機能がオフです。"
                else "画面を開けませんでした。"
            } finally {
                opening = false
            }
        }
    }

    private fun document(template: String, page: JSONObject, dark: Boolean): String {
        val config = JSONObject().put("token", token).put("html", page.getString("html"))
            .put("csp", page.optJSONObject("csp") ?: JSONObject())
            // A computer keeps them, and sends them with the page.
            .put("arguments", page.optJSONObject("arguments") ?: JSONObject(view.arguments))
            .put("result", page.optJSONObject("tool_result") ?: JSONObject(view.result))
            .put("platform", "mobile").put("locale", Locale.getDefault().toLanguageTag())
            .put("timeZone", TimeZone.getDefault().id)
        theme(dark).let { config.put("theme", it.get("theme")).put("variables", it.get("variables")) }
        // Nothing in the data can end the script it stands in.
        return template.replace(PLACEHOLDER, config.toString().replace("<", "\\u003c"))
    }

    fun show(dark: Boolean) {
        if (html != null) tell(theme(dark).toString())
    }

    private fun theme(dark: Boolean) = JSONObject().put("theme", if (dark) "dark" else "light").put("variables",
        JSONObject().put("--color-background-primary", if (dark) "#1c1c1e" else "#ffffff")
            .put("--color-background-secondary", if (dark) "#2c2c2e" else "#f2f2f7")
            .put("--color-text-primary", if (dark) "#ffffff" else "#1c1c1e")
            .put("--color-text-secondary", if (dark) "#aeaeb2" else "#636366")
            .put("--color-border-primary", if (dark) "#3a3a3c" else "#d1d1d6")
            .put("--font-sans", "system-ui, sans-serif"))

    /** The page's own frame can call the bridge too, but it does not know the token. */
    fun receive(message: String) {
        val asked = try {
            JSONObject(message)
        } catch (_: JSONException) {
            return
        }
        if (asked.stringOrNull("token") != token) return
        if (asked.stringOrNull("type") == "size") {
            height = asked.optInt("height", height).coerceIn(40, 720)
            return
        }
        val id = asked.stringOrNull("id") ?: return
        scope.launch {
            val answer = JSONObject().put("id", id)
            try {
                answer.put("result", answer(asked))
            } catch (e: CancellationException) {
                throw e
            } catch (_: AuthExpired) {
                return@launch expired()
            } catch (e: Exception) {
                answer.put("error", e.message ?: BAD_RESPONSE)
            }
            tell(answer.toString())
        }
    }

    private suspend fun answer(asked: JSONObject): Any {
        when (asked.stringOrNull("type")) {
            "call" -> {
                val tool = asked.getString("tool")
                val call = JSONObject().put("action", "call").put("tool_name", tool)
                    .put("arguments", asked.optJSONObject("arguments") ?: JSONObject())
                result(operate(view.id, call))?.let { return it }
                if (!ask("${view.service} で「$tool」を実行しますか？ 内容が変わることがあります。", "実行する")) throw Refused()
                return result(operate(view.id, call.put("confirmed", true))) ?: throw ApiError(BAD_RESPONSE)
            }
            "read" -> return result(operate(view.id,
                JSONObject().put("action", "read").put("uri", asked.getString("uri")))) ?: throw ApiError(BAD_RESPONSE)
            "link" -> {
                val url = asked.getString("url")
                if (!url.startsWith("https://", ignoreCase = true) || !ask("$url を開きますか？", "開く")) throw Refused()
                openLink(url)
            }
            "message" -> suggest(asked.getString("text"))
            else -> throw ApiError(BAD_RESPONSE)
        }
        return JSONObject()
    }

    /** Null when the person has to agree first. */
    private fun result(answer: JSONObject): Any? =
        if (answer.stringOrNull("status") == "result") answer.opt("result") ?: JSONObject() else null

    private suspend fun ask(text: String, accept: String): Boolean {
        val question = Question(text, accept)
        questions.add(question)
        try {
            return question.answer.await()
        } finally {
            questions.remove(question)
        }
    }

    /** One web view for as long as the conversation is shown: a list drops rows out of sight. */
    fun webView(context: Context, html: String): WebView {
        web?.let { shown ->
            (shown.parent as? ViewGroup)?.removeView(shown)
            return shown
        }
        return mcpWebView(context, this, html).also { web = it }
    }

    fun close() {
        tell = {}
        web?.destroy()
        web = null
    }

    fun decide(question: Question, agreed: Boolean) {
        question.answer.complete(agreed)
    }

    companion object {
        const val PLACEHOLDER = "__MCP_APP_CONFIG__"
        const val ASSET = "mcp-app-host.html"
    }
}

/** The pages of the conversation on screen. */
internal class McpApps(private val create: (McpAppView) -> McpAppPage) {
    private val pages = mutableMapOf<String, McpAppPage>()
    fun page(view: McpAppView) = pages.getOrPut(view.id) { create(view) }
    fun close() {
        pages.values.forEach(McpAppPage::close)
        pages.clear()
    }
}

@Composable
internal fun rememberMcpApps(
    operate: suspend (String, JSONObject) -> JSONObject,
    expired: () -> Unit,
    /** Gets text a page wants to send. The person sends it. */
    suggest: (String) -> Unit,
): McpApps {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val currentSuggest by rememberUpdatedState(suggest)
    val apps = remember {
        McpApps { view ->
            McpAppPage(view, scope, operate, expired, { currentSuggest(it) }) { url ->
                runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url))) }
            }
        }
    }
    DisposableEffect(apps) { onDispose(apps::close) }
    return apps
}

/** `autoOpen`: the newest page opens by itself. Older ones wait for a press, as each asks a server. */
@Composable
internal fun McpAppPanel(apps: McpApps, view: McpAppView, autoOpen: Boolean) {
    val context = LocalContext.current
    val dark = isSystemInDarkTheme()
    val page = apps.page(view)
    val open = {
        page.open(context.assets.open(McpAppPage.ASSET).bufferedReader().use { it.readText() }, dark)
    }
    LaunchedEffect(page) { if (autoOpen && page.error == null) open() }
    LaunchedEffect(page, dark) { page.show(dark) }
    val colors = MaterialTheme.colorScheme
    val html = page.html
    if (html == null) {
        Column {
            OutlinedButton(onClick = open, enabled = !page.opening) {
                Text(if (page.opening) "${view.service} の画面を開いています…" else "${view.service} の画面を開く")
            }
            page.error?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = colors.onSurfaceVariant) }
        }
        return
    }
    Surface(Modifier.fillMaxWidth(), color = colors.surface,
        shape = RoundedCornerShape(if (page.bordered) 14.dp else 0.dp),
        border = if (page.bordered) BorderStroke(1.dp, colors.outlineVariant) else null) {
        Column {
            AndroidView({ page.webView(it, html) }, Modifier.fillMaxWidth().height(page.height.dp))
            page.questions.firstOrNull()?.let { question ->
                Column(Modifier.padding(horizontal = 12.dp, vertical = 8.dp)) {
                    Text(question.text, style = MaterialTheme.typography.bodyMedium)
                    Row(Modifier.align(Alignment.End), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        TextButton(onClick = { page.decide(question, false) }) { Text("やめる") }
                        Button(onClick = { page.decide(question, true) }) { Text(question.accept) }
                    }
                }
            }
            HorizontalDivider(color = colors.outlineVariant)
            Text("${view.service} が提供する画面", Modifier.padding(horizontal = 12.dp, vertical = 5.dp),
                style = MaterialTheme.typography.labelSmall, color = colors.onSurfaceVariant)
        }
    }
}

@SuppressLint("SetJavaScriptEnabled")
internal fun mcpWebView(context: Context, page: McpAppPage, html: String): WebView = WebView(context).apply {
    setBackgroundColor(Color.TRANSPARENT)
    settings.javaScriptEnabled = true
    settings.allowFileAccess = false
    settings.allowContentAccess = false
    settings.setGeolocationEnabled(false)
    settings.mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
    settings.cacheMode = WebSettings.LOAD_NO_CACHE
    webViewClient = object : WebViewClient() {
        // The document stays; its policy says which frames may load.
        override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest) =
            request.isForMainFrame || request.url.scheme !in setOf("https", "about")
    }
    addJavascriptInterface(object {
        @JavascriptInterface
        fun postMessage(message: String) {
            post { page.receive(message) }
        }
    }, "TachyonMcpApp")
    page.tell = { message ->
        // A string literal of JSON is one of JavaScript too.
        evaluateJavascript("window.mcpAppReceive(JSON.parse(${JSONObject.quote(message)}))", null)
    }
    loadDataWithBaseURL(null, html, "text/html", "utf-8", null)
}
