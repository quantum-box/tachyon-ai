package com.quantumbox.tachyonai

import kotlinx.coroutines.Deferred

internal suspend fun sampleDictation(stop: Deferred<Unit>, partial: (String) -> Unit): String =
    error("Offline demo is unavailable in release builds")
