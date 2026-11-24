package dev.meain.dashy.ui

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Bitmap
import android.webkit.JavascriptInterface
import android.webkit.WebView
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import dev.meain.dashy.MdImageResult
import kotlinx.serialization.json.JsonPrimitive

/** How markdown images are loaded where the text is shown: a thread reads Mac files through its agent. */
val LocalMdImages = staticCompositionLocalOf<suspend (String) -> MdImageResult> { { MdImageResult(error = "Images are not available here") } }

/** A standalone `![alt](src)` line: the picture, tap to zoom; a small note when it can't be loaded. */
@Composable
fun MdImage(alt: String, src: String) {
    val load = LocalMdImages.current
    var result by remember(src) { mutableStateOf<MdImageResult?>(null) }
    var zoom by remember { mutableStateOf(false) }
    LaunchedEffect(src) { result = load(src) }
    val bmp = result?.bitmap
    if (bmp != null) {
        Image(
            bmp.asImageBitmap(), alt.ifBlank { null }, contentScale = ContentScale.Fit,
            modifier = Modifier.fillMaxWidth().heightIn(max = 360.dp).clip(RoundedCornerShape(8.dp)).clickable { zoom = true },
        )
        if (zoom) ZoomImageDialog(bmp, alt.ifBlank { src.substringAfterLast('/') }) { zoom = false }
    } else {
        Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(8.dp)).background(DC.quietBg).padding(10.dp)) {
            Text("🖼 " + alt.ifBlank { src.substringAfterLast('/') }, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = DC.muted)
            Text(src, fontFamily = Mono, fontSize = 11.sp, color = DC.faint, maxLines = 2)
            Text(result?.error ?: "Loading…", fontSize = 11.sp, color = if (result == null) DC.faint else DC.err)
        }
    }
}

/** A full-screen viewer: pinch to zoom, drag to pan, the source above it. */
@Composable
fun ZoomImageDialog(bmp: Bitmap, title: String, onClose: () -> Unit) {
    var scale by remember { mutableFloatStateOf(1f) }
    var offset by remember { mutableStateOf(Offset.Zero) }
    Dialog(onClose, DialogProperties(usePlatformDefaultWidth = false)) {
        Box(Modifier.fillMaxSize().background(Color(0xF0000000))) {
            Image(
                bmp.asImageBitmap(), title, contentScale = ContentScale.Fit,
                modifier = Modifier.fillMaxSize()
                    .pointerInput(Unit) {
                        detectTransformGestures { _, pan, z, _ ->
                            scale = (scale * z).coerceIn(1f, 8f)
                            offset = if (scale == 1f) Offset.Zero else offset + pan
                        }
                    }
                    .graphicsLayer(scaleX = scale, scaleY = scale, translationX = offset.x, translationY = offset.y),
            )
            Row(Modifier.fillMaxWidth().background(Color(0x99000000)).padding(start = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(title, color = Color.White, fontSize = 13.sp, maxLines = 1, modifier = Modifier.weight(1f))
                IconButton(onClose) { Icon(Icons.Default.Close, "Close", tint = Color.White) }
            }
        }
    }
}

private const val MERMAID_ASSET = "mermaid/mermaid.min.js"

/** True when the build bundled mermaid.js (see the copyMermaid task in app/build.gradle.kts). */
fun mermaidBundled(ctx: Context): Boolean = runCatching { ctx.assets.open(MERMAID_ASSET).close(); true }.getOrDefault(false)

/** The page mermaid renders in; [code] is passed as a JSON string, never as markup. */
fun mermaidHtml(code: String, dark: Boolean): String = """
<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<style>html,body{margin:0;background:transparent}#d{padding:4px}#d svg{max-width:100%;height:auto}</style>
<script src="mermaid.min.js"></script></head><body><div id="d"></div><script>
mermaid.initialize({startOnLoad:false,theme:${if (dark) "\"dark\"" else "\"default\""},securityLevel:"strict"});
mermaid.render("m",${JsonPrimitive(code)}).then(function(r){document.getElementById("d").innerHTML=r.svg;
 setTimeout(function(){Dashy.size(document.body.scrollHeight)},30);})
 .catch(function(e){Dashy.fail(String(e&&e.message||e));});
</script></body></html>
""".trimIndent()

private class MermaidBridge(val onSize: (Int) -> Unit, val onFail: (String) -> Unit) {
    @JavascriptInterface fun size(px: Int) = onSize(px)
    @JavascriptInterface fun fail(msg: String) = onFail(msg)
}

/**
 * A ```mermaid block drawn in a WebView with the bundled mermaid.js; tap opens it full screen. Without the asset,
 * or when the diagram fails to parse, it is the code under a "Diagram" label.
 */
@SuppressLint("SetJavaScriptEnabled", "JavascriptInterface")
@Composable
fun MermaidBlock(code: String) {
    val ctx = LocalContext.current
    val bundled = remember { mermaidBundled(ctx) }
    var failed by remember(code) { mutableStateOf<String?>(null) }
    var full by remember { mutableStateOf(false) }
    if (!bundled || failed != null) {
        Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text("Diagram" + (failed?.let { " (could not render: ${it.take(80)})" } ?: ""), fontSize = 11.sp, fontWeight = FontWeight.Bold, color = DC.faint)
            CodeBox(code, maxHeight = 320)
        }
        return
    }
    // The page reports its height in CSS pixels, which are dp with a device-width viewport.
    var cssHeight by remember(code) { mutableStateOf(0) }
    Box(
        Modifier.fillMaxWidth().clip(RoundedCornerShape(8.dp)).background(DC.card)
            .height(if (cssHeight > 0) cssHeight.dp.coerceAtMost(420.dp) else 120.dp),
    ) {
        MermaidView(code, onSize = { cssHeight = it + 8 }, onFail = { failed = it }, Modifier.fillMaxSize())
        // A transparent layer takes the tap, so the WebView doesn't scroll inside the thread.
        Box(Modifier.fillMaxSize().clickable { full = true })
    }
    if (full) Dialog({ full = false }, DialogProperties(usePlatformDefaultWidth = false)) {
        Box(Modifier.fillMaxSize().background(DC.bg)) {
            MermaidView(code, onSize = {}, onFail = {}, Modifier.fillMaxSize(), zoomable = true)
            IconButton({ full = false }, Modifier.align(Alignment.TopEnd).padding(4.dp).size(40.dp)) { Icon(Icons.Default.Close, "Close", tint = DC.text) }
        }
    }
}

@SuppressLint("SetJavaScriptEnabled", "JavascriptInterface")
@Composable
private fun MermaidView(code: String, onSize: (Int) -> Unit, onFail: (String) -> Unit, modifier: Modifier, zoomable: Boolean = false) {
    val dark = DC.dark
    AndroidView(factory = { c ->
        WebView(c).apply {
            setBackgroundColor(android.graphics.Color.TRANSPARENT)
            settings.javaScriptEnabled = true
            settings.allowFileAccess = false
            settings.allowContentAccess = false
            settings.blockNetworkLoads = true
            settings.builtInZoomControls = zoomable
            settings.displayZoomControls = false
            settings.useWideViewPort = zoomable
            settings.loadWithOverviewMode = zoomable
            isVerticalScrollBarEnabled = zoomable
            addJavascriptInterface(MermaidBridge({ h -> post { onSize(h) } }, { m -> post { onFail(m) } }), "Dashy")
            loadDataWithBaseURL("file:///android_asset/mermaid/", mermaidHtml(code, dark), "text/html", "utf-8", null)
        }
    }, modifier = modifier)
}
