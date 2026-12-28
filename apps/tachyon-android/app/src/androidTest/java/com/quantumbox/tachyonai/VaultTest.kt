package com.quantumbox.tachyonai

import android.content.Context
import android.content.ContextWrapper
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.*
import org.junit.Test

class VaultTest {
    @Test fun credentialsRoundTripThroughAndroidKeystoreAndClearOnLogout() {
        val app = InstrumentationRegistry.getInstrumentation().targetContext
        val prefs = app.getSharedPreferences("vault-test", Context.MODE_PRIVATE)
        val isolated = object : ContextWrapper(app) {
            override fun getSharedPreferences(name: String?, mode: Int) = prefs
        }
        val vault = KeystoreVault(isolated)
        vault.write("sample credential")
        assertFalse(prefs.all.values.any { it.toString().contains("sample credential") })
        assertEquals("sample credential", KeystoreVault(isolated).read())
        vault.write(null)
        assertNull(KeystoreVault(isolated).read())
    }
}
