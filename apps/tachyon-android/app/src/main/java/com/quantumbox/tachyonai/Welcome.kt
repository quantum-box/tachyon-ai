package com.quantumbox.tachyonai

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowForward
import androidx.compose.material3.*
import androidx.compose.runtime.Composable
import androidx.compose.ui.*
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.*
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.*
import kotlin.math.*
import kotlin.random.Random

private val Night = Color(0xFF040819)
private val Ice = Color(0xFFACECFF)
private val dark = darkColorScheme(
    primary = Color(0xFFA9C6FF), onPrimary = Color(0xFF082453),
    primaryContainer = Color(0xFF203768), onPrimaryContainer = Color(0xFFDBE8FF),
    background = Night, surface = Color(0xFF0D1325), onSurface = Color(0xFFF1F5FF),
    surfaceContainer = Color(0xFF181F34), surfaceContainerLow = Color(0xFF10182A),
    onSurfaceVariant = Color(0xFFABB5CE), outlineVariant = Color(0xFF313C56)
)
private val light = lightColorScheme(
    primary = Color(0xFF265ACB), onPrimary = Color.White,
    primaryContainer = Color(0xFFDFEAFF), onPrimaryContainer = Color(0xFF122C60),
    background = Color(0xFFF6F8FE), surface = Color.White, onSurface = Color(0xFF141D34),
    surfaceContainer = Color(0xFFEDF1FB), surfaceContainerLow = Color(0xFFF5F7FC),
    onSurfaceVariant = Color(0xFF576580), outlineVariant = Color(0xFFDCE2F0)
)

@Composable
fun TachyonTheme(content: @Composable () -> Unit) {
    MaterialTheme(colorScheme = if (isSystemInDarkTheme()) dark else light) { Surface(content = content) }
}

@Composable
fun Brand(size: Dp) {
    Image(painterResource(R.drawable.tachyon), null, Modifier.size(size).clip(RoundedCornerShape(25)))
}

@Composable
private fun Sky() {
    Canvas(Modifier.fillMaxSize()) {
        val w = size.width
        val h = size.height
        val focus = Offset(w * .5f, h * .29f)
        drawRect(Brush.radialGradient(listOf(Color(0xFF123269), Night), focus, min(w, h) * .83f))
        val random = Random(41)
        repeat(115) {
            drawCircle(Ice.copy(alpha = random.nextFloat() * .7f), (.3f + random.nextFloat() * .65f).dp.toPx(),
                Offset(random.nextFloat() * w, random.nextFloat() * h * .7f))
        }
        repeat(2) { side ->
            repeat(24) { line ->
                val path = Path()
                for (step in 0..100) {
                    val t = step / 100f
                    val x = w * (if (side == 0) t else 1 - t)
                    val y = focus.y + w * ((.5f - t) * .54f + (.05f + line * .007f) * sin(t * 5.8f + line * .042f))
                    if (step == 0) path.moveTo(x, y) else path.lineTo(x, y)
                }
                val tint = if (side == 0) Ice else Color(0xFF748BFF)
                drawPath(path, tint.copy(alpha = .22f - line * .007f),
                    style = androidx.compose.ui.graphics.drawscope.Stroke(.65.dp.toPx()))
            }
        }
    }
}

@Composable
fun Welcome(page: Page, account: Account, login: () -> Unit) {
    MaterialTheme(colorScheme = dark) {
        Box(Modifier.fillMaxSize().background(Night)) {
            Sky()
            Column(
                Modifier.align(Alignment.Center).widthIn(max = 450.dp).fillMaxSize()
                    .safeDrawingPadding().verticalScroll(rememberScrollState()).padding(28.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.Center
            ) {
                Spacer(Modifier.weight(1.4f))
                Brand(116.dp)
                Spacer(Modifier.height(26.dp))
                Text("Tachyon AI", color = Color.White, fontSize = 40.sp,
                    fontWeight = FontWeight.SemiBold, letterSpacing = (-1.4).sp)
                Spacer(Modifier.height(12.dp))
                Text("いつものチャットを、手のひらで。", color = Color(0xFFBFCEE8), fontSize = 16.sp)
                Spacer(Modifier.height(48.dp))
                Spacer(Modifier.weight(2f))
                when (page) {
                    Page.Authorizing -> {
                        BackHandler { account.cancel() }
                        CircularProgressIndicator(Modifier.size(28.dp), Ice)
                        Text("ブラウザでログイン後、この画面に戻ってください。",
                            Modifier.padding(vertical = 20.dp), Color.White, textAlign = TextAlign.Center)
                        TextButton(onClick = account::cancel) { Text("キャンセル") }
                    }
                    is Page.SignedOut -> {
                        if (page.error != null) {
                            Text(page.error, color = dark.error, textAlign = TextAlign.Center)
                            TextButton(onClick = account::restore) { Text("再試行") }
                        }
                        Button(onClick = login, modifier = Modifier.fillMaxWidth().heightIn(min = 58.dp),
                            colors = ButtonDefaults.buttonColors(containerColor = Color.White, contentColor = Night)) {
                            Text("Tachyon でログイン", fontWeight = FontWeight.Bold, fontSize = 16.sp)
                            Spacer(Modifier.width(12.dp))
                            Icon(Icons.AutoMirrored.Filled.ArrowForward, null, Modifier.size(20.dp))
                        }
                        if (demoFactory != null) {
                            Spacer(Modifier.height(10.dp))
                            TextButton(onClick = account::demo) { Text("オフラインデモを試す", color = Ice) }
                        }
                    }
                    else -> CircularProgressIndicator(color = Ice)
                }
                Spacer(Modifier.height(20.dp))
            }
        }
    }
}
