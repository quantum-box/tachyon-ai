package com.quantumbox.tachyonai

import android.content.Context
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.After
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class WorkspaceEntryTest {
    private val context = ApplicationProvider.getApplicationContext<Context>()
    private var now = 1_000L
    private var boot = 7

    /** What a newly started app sees. */
    private fun entry(tenant: String = "a") = WorkspaceEntry(context, tenant, { now }, { boot })

    @After
    fun forget() = WorkspaceEntry.forget(context)

    @Test
    fun theOwnerIsAskedOnceInEightHoursAlsoAfterTheAppWasClosed() {
        WorkspaceEntry.forget(context)
        assertFalse(entry().opens)
        entry().verified()
        now += WorkspaceEntry.LIFETIME - 1
        assertTrue(entry().opens)
        assertFalse("another tenant", entry("b").opens)
        now += 1
        assertFalse(entry().opens)
    }

    @Test
    fun aRestartAndTheNextAccountAreAsked() {
        entry().verified()
        boot += 1
        now += 60_000
        assertFalse(entry().opens)
        boot = -1
        entry().verified()
        assertFalse("restarts cannot be told apart", entry().opens)
        boot = 8
        entry().verified()
        WorkspaceEntry.forget(context)
        assertFalse(entry().opens)
    }

    @Test
    fun anotherCompanyAndBackIsAskedUnlessTheQuestionIsOff() {
        entry().verified()
        WorkspaceEntry.leaveTenant(context)
        assertFalse(entry().opens)
        entry().asks = false
        WorkspaceEntry.leaveTenant(context)
        assertTrue(entry().opens)
    }

    @Test
    fun theQuestionStaysOffUntilTheAccountLeaves() {
        entry().asks = false
        now += WorkspaceEntry.LIFETIME * 2
        boot += 1
        assertTrue(entry().opens)
        WorkspaceEntry.forget(context)
        assertTrue(entry().asks)
        assertFalse(entry().opens)
    }
}
