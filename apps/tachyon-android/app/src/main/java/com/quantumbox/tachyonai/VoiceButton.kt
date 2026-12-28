package com.quantumbox.tachyonai

import android.Manifest.permission.RECORD_AUDIO
import android.content.Context
import android.content.pm.PackageManager.PERMISSION_GRANTED
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.*
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.flow.flowOn
import kotlin.math.sqrt

private fun microphone(context: Context, stop: Deferred<Unit>, level: (Float) -> Unit) = flow {
    if (context.checkSelfPermission(RECORD_AUDIO) != PERMISSION_GRANTED) throw ApiError(DENIED)
    val min = AudioRecord.getMinBufferSize(24_000, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
    if (min <= 0) throw ApiError("この端末ではマイクを利用できません。")
    val input = AudioRecord(MediaRecorder.AudioSource.VOICE_RECOGNITION, 24_000,
        AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT, maxOf(min, 9_600))
    try {
        currentCoroutineContext().ensureActive()
        if (stop.isCompleted) return@flow
        input.startRecording()
        if (input.recordingState != AudioRecord.RECORDSTATE_RECORDING) throw ApiError("録音を開始できませんでした。")
        val samples = ShortArray(2_400)
        while (!stop.isCompleted) {
            currentCoroutineContext().ensureActive()
            val n = input.read(samples, 0, samples.size)
            if (n <= 0) throw ApiError("マイクから音が届きませんでした。")
            val pcm = ByteBuffer.allocate(n * 2).order(ByteOrder.LITTLE_ENDIAN)
            var sum = 0.0
            for (i in 0 until n) {
                pcm.putShort(samples[i])
                sum += samples[i].toDouble() * samples[i]
            }
            level((sqrt(sum / n) * 6 / Short.MAX_VALUE).toFloat().coerceAtMost(1f))
            emit(pcm.array())
        }
    } finally {
        input.release()
    }
}.flowOn(Dispatchers.IO)

private const val DENIED = "マイクを使用できません。Android の設定から Tachyon AI のマイクを許可してください。"

private sealed interface VoicePhase {
    data object Consent : VoicePhase
    data object Permission : VoicePhase
    data object Recording : VoicePhase
    data object Finishing : VoicePhase
    data class Error(val message: String) : VoicePhase
}

@Composable
fun VoiceButton(chat: Chat, enabled: Boolean, onText: (String) -> Unit) {
    key(chat, chat.session?.id, enabled) {
        var showing by remember { mutableStateOf(false) }
        IconButton(onClick = { showing = true }, enabled = enabled) {
            val ink = LocalContentColor.current
            Canvas(Modifier.size(24.dp).semantics { contentDescription = "音声入力" }) {
                val u = size.width / 24
                drawRoundRect(ink, Offset(9*u, 2*u), Size(6*u, 12*u), CornerRadius(3*u))
                drawArc(ink, 0f, 180f, false, Offset(5*u, 4*u), Size(14*u, 14*u), style = Stroke(2*u, cap = StrokeCap.Round))
                drawLine(ink, Offset(12*u, 18*u), Offset(12*u, 22*u), 2*u, StrokeCap.Round)
            }
        }
        if (showing) VoiceDialog(chat, onText) { showing = false }
    }
}

@Composable
private fun VoiceDialog(chat: Chat, onText: (String) -> Unit, close: () -> Unit) {
    val context = LocalContext.current
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val scope = rememberCoroutineScope()
    val deliver by rememberUpdatedState(onText)
    var phase by remember { mutableStateOf<VoicePhase>(VoicePhase.Consent) }
    var partial by remember { mutableStateOf("") }
    var level by remember { mutableFloatStateOf(0f) }
    val stop = remember { CompletableDeferred<Unit>() }

    fun dismiss() {
        scope.cancel()
        close()
    }

    DisposableEffect(lifecycle) {
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_STOP) dismiss()
        }
        lifecycle.addObserver(observer)
        onDispose { lifecycle.removeObserver(observer) }
    }

    fun start() {
        if (!lifecycle.currentState.isAtLeast(Lifecycle.State.STARTED)) return dismiss()
        phase = VoicePhase.Recording
        scope.launch {
            try {
                val text = if (chat.isDemo) {
                    sampleDictation(stop) { partial = it }
                } else {
                    val audio = microphone(context.applicationContext, stop) { level = it }
                    transcribeVoice(requireNotNull(chat.tenantApi), audio) { partial = it }
                }
                ensureActive()
                if (chat.scope.isActive && lifecycle.currentState.isAtLeast(Lifecycle.State.STARTED)) deliver(text)
                close()
            } catch (_: TimeoutCancellationException) {
                phase = VoicePhase.Error("文字起こしがタイムアウトしました。")
            } catch (e: CancellationException) {
                throw e
            } catch (_: AuthExpired) {
                ensureActive()
                if (chat.scope.isActive) chat.expire()
                close()
            } catch (e: Exception) {
                phase = VoicePhase.Error(when (e) {
                    is SecurityException -> DENIED
                    is ApiError -> e.message.orEmpty()
                    else -> "音声入力に失敗しました。接続とマイクをご確認ください。"
                })
            }
        }
    }

    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        if (phase == VoicePhase.Permission) {
            if (granted) start() else phase = VoicePhase.Error(DENIED)
        }
    }
    LaunchedEffect(Unit) { if (chat.isDemo) start() }
    val scroll = rememberScrollState()
    LaunchedEffect(scroll.maxValue) { scroll.scrollTo(scroll.maxValue) }
    AlertDialog(
        onDismissRequest = ::dismiss,
        title = { Text(when {
            chat.isDemo -> "音声入力のデモ"
            phase == VoicePhase.Recording -> "録音中"
            phase == VoicePhase.Finishing -> "文字起こし中…"
            else -> "音声入力"
        }) },
        text = {
            when (val current = phase) {
                VoicePhase.Consent -> Text("音声を OpenAI に送って文字にします。録音開始後は利用料がかかる場合があります。文字は送信前に編集できます。")
                VoicePhase.Permission -> Text("マイクの使用を許可してください。")
                is VoicePhase.Error -> Text(current.message, color = MaterialTheme.colorScheme.error)
                else -> Column(verticalArrangement = Arrangement.spacedBy(16.dp)) {
                    if (chat.isDemo) Text("サンプルです。マイクは使いません。")
                    else if (current == VoicePhase.Recording) LinearProgressIndicator(progress = { level })
                    if (current == VoicePhase.Finishing) LinearProgressIndicator()
                    Text(partial.ifBlank { if (current == VoicePhase.Recording) "話してください…" else "処理しています…" },
                        Modifier.heightIn(max = 200.dp).verticalScroll(scroll), style = MaterialTheme.typography.bodyLarge)
                }
            }
        },
        confirmButton = {
            when (phase) {
                VoicePhase.Consent -> if (!chat.isDemo) Button(onClick = {
                    if (context.checkSelfPermission(RECORD_AUDIO) == PERMISSION_GRANTED) start()
                    else {
                        phase = VoicePhase.Permission
                        permission.launch(RECORD_AUDIO)
                    }
                }) { Text("録音を開始") }
                VoicePhase.Recording -> Button(onClick = {
                    phase = VoicePhase.Finishing
                    stop.complete(Unit)
                }) { Text("入力を終了") }
                else -> Unit
            }
        },
        dismissButton = {
            TextButton(onClick = ::dismiss) { Text(if (phase is VoicePhase.Error) "閉じる" else "キャンセル") }
        }
    )
}
