package com.quantumbox.tachyonai

import kotlinx.coroutines.Deferred
import kotlinx.coroutines.delay

internal suspend fun sampleDictation(stop: Deferred<Unit>, partial: (String) -> Unit): String {
    val text = "明日の予定を確認してください。"
    for (n in 1..text.length) {
        if (stop.isCompleted) break
        partial(text.take(n))
        delay(80)
    }
    stop.await()
    return text
}
