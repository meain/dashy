package dev.meain.dashy.ui

import androidx.compose.runtime.staticCompositionLocalOf
import dev.meain.dashy.ResolvedPath

/** Chat file links where the text is shown: [lookup] returns the file a code span names (null while unknown or not a file), [open] opens it. */
class PathLinks(val lookup: (String) -> ResolvedPath?, val open: (ResolvedPath) -> Unit)

val LocalPathLinks = staticCompositionLocalOf<PathLinks?> { null }
