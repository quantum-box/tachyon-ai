package com.quantumbox.tachyonai

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.provider.OpenableColumns
import java.io.ByteArrayOutputStream
import java.util.Base64
import java.util.UUID
import kotlin.math.max
import kotlin.math.min
import org.json.JSONObject

/** A file sent along with a chat message. */
data class ChatAttachment(
    val id: String = UUID.randomUUID().toString(),
    val filename: String,
    /** A MIME type the agent API accepts. */
    val contentType: String,
    val data: ByteArray,
) {
    val isImage: Boolean get() = contentType.startsWith("image/")

    internal fun json(): JSONObject = JSONObject().put("filename", filename)
        .put("content_type", contentType).put("data", Base64.getEncoder().encodeToString(data))
}

class AttachmentError(message: String) : Exception(message)

/** Turns a picked file or photo into an attachment the agent API accepts. */
object AttachmentLoader {
    /// Base64 adds a third, and the request also carries the message itself.
    const val maximumTotalBytes = 3_400_000
    private const val imagePassThroughBytes = 1_200_000
    private const val imageMaximumPixels = 2048
    private const val readLimit = 20 * 1024 * 1024
    private val acceptedImages = mapOf(
        "jpg" to "image/jpeg", "jpeg" to "image/jpeg", "png" to "image/png",
        "gif" to "image/gif", "webp" to "image/webp",
    )

    fun load(context: Context, uri: Uri): ChatAttachment {
        val resolver = context.contentResolver
        val name = displayName(context, uri)
        val bytes = read(resolver, uri, name)
        val type = resolver.getType(uri)
        val extension = name.substringAfterLast('.', "").lowercase()
        val image = type?.startsWith("image/") == true || extension in acceptedImages ||
            extension in setOf("heic", "heif", "bmp", "tif", "tiff")
        if (image) return image(bytes, name, type, extension)
        return text(bytes, name, extension)
    }

    private fun displayName(context: Context, uri: Uri): String {
        val raw = context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) it.getString(0) else null
        }.orEmpty().substringAfterLast('/').filterNot { it.isISOControl() || it == '\\' }
            .take(120)
        return raw.ifBlank { "ファイル" }
    }

    private fun read(resolver: android.content.ContentResolver, uri: Uri, name: String): ByteArray {
        val output = ByteArrayOutputStream()
        requireNotNull(resolver.openInputStream(uri)) { "「$name」を読み込めませんでした" }.use { input ->
            val chunk = ByteArray(8192)
            while (true) {
                val count = input.read(chunk)
                if (count <= 0) break
                if (output.size() + count > readLimit) throw AttachmentError("「$name」は大きすぎます")
                output.write(chunk, 0, count)
            }
        }
        return output.toByteArray()
    }

    private fun image(bytes: ByteArray, name: String, type: String?, extension: String): ChatAttachment {
        val mime = acceptedImages[extension] ?: type
        if (mime in acceptedImages.values && bytes.size <= imagePassThroughBytes) {
            return ChatAttachment(filename = name, contentType = mime!!, data = bytes)
        }
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) {
            throw AttachmentError("「$name」を読み込めませんでした")
        }
        var sample = 1
        while (max(bounds.outWidth, bounds.outHeight) / sample > imageMaximumPixels) sample *= 2
        val bitmap = BitmapFactory.decodeByteArray(bytes, 0, bytes.size, BitmapFactory.Options().apply {
            inSampleSize = sample
        }) ?: throw AttachmentError("「$name」を読み込めませんでした")
        val scale = min(1f, imageMaximumPixels.toFloat() / max(bitmap.width, bitmap.height))
        val scaled = if (scale < 1f) {
            Bitmap.createScaledBitmap(bitmap,
                max(1, (bitmap.width * scale).toInt()), max(1, (bitmap.height * scale).toInt()), true)
        } else bitmap
        val output = ByteArrayOutputStream()
        if (!scaled.compress(Bitmap.CompressFormat.JPEG, 80, output)) {
            if (scaled !== bitmap) scaled.recycle()
            bitmap.recycle()
            throw AttachmentError("「$name」を読み込めませんでした")
        }
        if (scaled !== bitmap) scaled.recycle()
        bitmap.recycle()
        val base = name.substringBeforeLast('.', name)
        return ChatAttachment(filename = "$base.jpg", contentType = "image/jpeg", data = output.toByteArray())
    }

    private fun text(bytes: ByteArray, name: String, extension: String): ChatAttachment {
        val valid = bytes.none { it == 0.toByte() } &&
            runCatching { bytes.decodeToString(throwOnInvalidSequence = true) }.isSuccess
        if (!valid) throw AttachmentError("「$name」は添付できません (画像とテキスト形式のファイルに対応しています)")
        return ChatAttachment(filename = name, contentType = textMIME(extension), data = bytes)
    }

    private fun textMIME(extension: String): String = when (extension) {
        "csv" -> "text/csv"
        "html", "htm" -> "text/html"
        "json" -> "application/json"
        "xml" -> "application/xml"
        "yaml", "yml" -> "application/x-yaml"
        "md", "markdown" -> "text/markdown"
        else -> "text/plain"
    }
}
