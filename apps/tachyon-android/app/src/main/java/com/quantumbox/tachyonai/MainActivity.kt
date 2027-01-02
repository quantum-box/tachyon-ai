package com.quantumbox.tachyonai

import android.app.Application
import android.content.Intent
import android.os.Bundle
import androidx.core.net.toUri
import androidx.core.view.WindowCompat
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.fragment.app.FragmentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.viewModels
import androidx.compose.runtime.*
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.*

class MainActivity : FragmentActivity() {
    private val account by viewModels<Account>()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        setContent {
            TachyonTheme {
                val light = account.page is Page.SignedIn && !isSystemInDarkTheme()
                SideEffect {
                    val bars = WindowCompat.getInsetsController(window, window.decorView)
                    bars.isAppearanceLightStatusBars = light
                    bars.isAppearanceLightNavigationBars = light
                }
                when (val page = account.page) {
                    is Page.SignedIn -> key(page.chat) {
                        Conversation(page.chat, account::select, account::logout)
                    }
                    else -> Welcome(page, account) {
                        account.login { url -> startActivity(Intent(Intent.ACTION_VIEW, url.toUri())) }
                    }
                }
            }
        }
    }
}

sealed interface Page {
    data object Loading : Page
    data object Authorizing : Page
    data class SignedOut(val error: String? = null) : Page
    data class SignedIn(val chat: Chat) : Page
}

class Account(app: Application) : AndroidViewModel(app) {
    private val auth = Auth(app)
    private var action: Job? = null
    var page by mutableStateOf<Page>(Page.Loading)
        private set

    init {
        restore()
    }

    private fun change(busy: Page = Page.Loading, work: suspend () -> Page) {
        (page as? Page.SignedIn)?.chat?.close()
        action?.cancel()
        page = busy
        action = viewModelScope.launch {
            page = try {
                work()
            } catch (e: CancellationException) {
                throw e
            } catch (_: AuthExpired) {
                Page.SignedOut("ログインの有効期限が切れました。")
            } catch (_: Exception) {
                Page.SignedOut("アカウントを確認できませんでした。通信環境を確認して再度お試しください。")
            }
        }
    }

    private fun signedIn(login: Login) = Page.SignedIn(
        Chat(login, TachyonApi(login.selected.id, auth::token), viewModelScope) {
            logout(expired = true)
        }.also { it.loadLocalData(getApplication()) }
    )

    fun restore() = change { auth.restore()?.let(::signedIn) ?: Page.SignedOut() }

    fun login(browser: (String) -> Unit) = change(Page.Authorizing) {
        WorkspaceEntry.forget(getApplication())
        signedIn(auth.login(browser))
    }

    fun cancel() {
        action?.cancel()
        page = Page.SignedOut()
    }

    fun select(tenant: Tenant) {
        val current = (page as? Page.SignedIn)?.chat?.login ?: return
        if (tenant != current.selected) change {
            WorkspaceEntry.leaveTenant(getApplication())
            auth.select(tenant)
            signedIn(current.copy(selected = tenant))
        }
    }

    fun logout() = logout(expired = false)

    private fun logout(expired: Boolean) {
        val demo = (page as? Page.SignedIn)?.chat?.isDemo == true
        change {
            if (!demo) {
                WorkspaceEntry.forget(getApplication())
                if (!expired) WorkChoiceStore.forget(getApplication())
                auth.logout()
            }
            Page.SignedOut(if (expired) "もう一度ログインしてください。" else null)
        }
    }

    fun demo() {
        val api = demoFactory?.invoke() ?: return
        val tenant = Tenant("demo", "オフラインデモ")
        page = Page.SignedIn(Chat(Login(listOf(tenant), tenant), api, viewModelScope, isDemo = true) {})
    }
}
