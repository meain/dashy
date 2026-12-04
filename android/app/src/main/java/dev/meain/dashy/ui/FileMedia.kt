package dev.meain.dashy.ui

import android.annotation.SuppressLint
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.util.Base64
import android.webkit.MimeTypeMap
import android.webkit.WebView
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.content.FileProvider
import dev.meain.dashy.FsFile
import java.io.File

private val imageExts = setOf("png", "jpg", "jpeg", "gif", "webp", "bmp")
private val htmlExts = setOf("html", "htm")

fun ext(path: String) = path.substringAfterLast('.', "").lowercase()
fun isImagePath(path: String) = ext(path) in imageExts
fun isHtmlPath(path: String) = ext(path) in htmlExts
fun isMarkdownPath(path: String) = ext(path) in setOf("md", "markdown", "mdx")
/** Files with a rendered form, so the top bar offers a Rendered/Source toggle. */
fun canRenderPath(path: String) = isHtmlPath(path) || isMarkdownPath(path)
fun mimeFor(path: String): String =
    MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext(path)) ?: if (isHtmlPath(path)) "text/html" else "*/*"

/** Writes the file to the app cache and hands it to whatever app the user picks. */
fun openInOtherApp(context: Context, path: String, bytes: ByteArray) {
    val dir = File(context.cacheDir, "shared").apply { mkdirs(); listFiles()?.forEach { it.delete() } }
    val f = File(dir, path.substringAfterLast('/').ifBlank { "file" })
    f.writeBytes(bytes)
    val uri = FileProvider.getUriForFile(context, "${context.packageName}.files", f)
    val view = Intent(Intent.ACTION_VIEW).setDataAndType(uri, mimeFor(path)).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    context.startActivity(Intent.createChooser(view, "Open with").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
}

/** Writes text to the app cache and opens the share sheet for it as a file. */
fun shareTextFile(context: Context, name: String, text: String, mime: String) {
    val dir = File(context.cacheDir, "shared").apply { mkdirs(); listFiles()?.forEach { it.delete() } }
    val f = File(dir, name.substringAfterLast('/').ifBlank { "chat.md" })
    f.writeText(text)
    val uri = FileProvider.getUriForFile(context, "${context.packageName}.files", f)
    val send = Intent(Intent.ACTION_SEND).setType(mime).putExtra(Intent.EXTRA_STREAM, uri).putExtra(Intent.EXTRA_SUBJECT, f.name)
        .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    context.startActivity(Intent.createChooser(send, "Share chat").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
}

fun fileBytes(f: FsFile): ByteArray? = f.data?.let { Base64.decode(it, Base64.DEFAULT) } ?: f.text?.toByteArray()

@Composable
fun ImageFileView(file: FsFile) {
    val bmp: Bitmap? = remember(file.data) { fileBytes(file)?.let { BitmapFactory.decodeByteArray(it, 0, it.size) } }
    if (bmp == null) Text("Could not decode the image.", color = DC.muted, modifier = Modifier.padding(24.dp))
    else Box(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {
        Image(bmp.asImageBitmap(), null, contentScale = ContentScale.FillWidth, modifier = Modifier.fillMaxSize().padding(8.dp))
    }
}

@SuppressLint("SetJavaScriptEnabled")
@Composable
fun HtmlFileView(html: String) {
    AndroidView(factory = { c ->
        WebView(c).apply {
            settings.javaScriptEnabled = true
            settings.allowFileAccess = false
            settings.builtInZoomControls = true
            settings.displayZoomControls = false
            settings.loadWithOverviewMode = true
            settings.useWideViewPort = true
            loadDataWithBaseURL(null, html, "text/html", "utf-8", null)
        }
    }, modifier = Modifier.fillMaxSize())
}
