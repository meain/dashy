package dev.meain.dashy.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.material3.SnackbarHostState
import androidx.lifecycle.viewmodel.compose.viewModel
import dev.meain.dashy.ConnectionState
import dev.meain.dashy.DashyViewModel
import dev.meain.dashy.ReviewComment
import dev.meain.dashy.commentRange
import dev.meain.dashy.draftCount
import dev.meain.dashy.draftIds
import dev.meain.dashy.groupComments

private sealed interface Dialog {
    data class Edit(val c: ReviewComment) : Dialog
    data class Reply(val c: ReviewComment) : Dialog
    data class Delete(val c: ReviewComment) : Dialog
    /** The drafts shown when the dialog opened; exactly these are sent. */
    data class Send(val ids: List<String>) : Dialog
}

/** One comment: where it points, its state, body and replies; [actions] adds the buttons. */
@Composable
internal fun CommentCard(
    c: ReviewComment, actions: Boolean, onEdit: () -> Unit = {}, onDelete: () -> Unit = {},
    onResolve: () -> Unit = {}, onReply: () -> Unit = {},
) {
    Column(Modifier.fillMaxWidth().card(commentStateColor(c.state).copy(alpha = 0.5f)).padding(10.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            if (actions) Text(commentRange(c.anchor), fontFamily = Mono, fontSize = 12.sp, color = DC.muted, modifier = Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis)
            else Spacer(Modifier.weight(1f))
            Pill(c.state, commentStateColor(c.state))
        }
        if (actions && !c.anchor.subject.isNullOrBlank()) Text(c.anchor.subject.orEmpty(), fontSize = 11.sp, color = DC.faint, maxLines = 1, overflow = TextOverflow.Ellipsis)
        if (actions && c.anchor.quoted.isNotEmpty()) {
            Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(6.dp)).background(DC.codeBg).padding(6.dp)) {
                c.anchor.quoted.take(3).forEach { Text(it, color = DC.codeFg, fontFamily = Mono, fontSize = 11.sp, maxLines = 1, overflow = TextOverflow.Ellipsis) }
            }
        }
        Text(c.body, fontSize = 14.sp)
        c.replies.forEach { r ->
            Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(8.dp)).background(DC.quietBg).padding(8.dp)) {
                Text(r.author.ifBlank { "Reply" }, fontSize = 11.sp, fontWeight = FontWeight.Bold, color = DC.muted)
                Text(r.text, fontSize = 13.sp)
            }
        }
        if (actions) Row(horizontalArrangement = Arrangement.spacedBy(2.dp)) {
            TextButton(onEdit) { Text("Edit") }
            TextButton(onReply) { Text("Reply") }
            TextButton(onResolve) { Text(if (c.state == "resolved") "Reopen" else "Resolve") }
            if (c.state == "draft") TextButton(onDelete) { Text("Delete", color = DC.err) }
        }
    }
}

@Composable
fun CommentsScreen(vm: DashyViewModel, agentId: String, snackbar: SnackbarHostState, onBack: () -> Unit) {
    val rv: ReviewViewModel = viewModel()
    val conn by vm.connection.collectAsState()
    val enabled = conn is ConnectionState.Connected
    LaunchedEffect(agentId, enabled) {
        rv.attach(agentId)
        if (enabled) rv.refreshComments()
    }
    LaunchedEffect(rv.comments) { if (rv.commentsLoaded) vm.setDrafts(draftCount(rv.comments)) }
    var dialog by remember { mutableStateOf<Dialog?>(null) }
    val drafts = draftCount(rv.comments)
    val groups = groupComments(rv.comments)

    RvPage(
        title = "Comments", subtitle = null, snackbar = snackbar, onBack = onBack, vm = vm, rv = rv,
        bottomBar = {
            if (drafts > 0) Column(Modifier.fillMaxWidth().background(DC.card).padding(10.dp)) {
                Button({ dialog = Dialog.Send(draftIds(rv.comments)) }, enabled = enabled, modifier = Modifier.fillMaxWidth().height(46.dp), shape = RoundedCornerShape(12.dp)) {
                    Text("Send $drafts draft${if (drafts == 1) "" else "s"} to the agent")
                }
            }
        },
    ) { pad ->
        LazyColumn(Modifier.padding(pad), contentPadding = PaddingValues(12.dp, 4.dp, 12.dp, 24.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            if (groups.isEmpty()) item {
                Text(if (rv.commentsLoaded) "No comments yet. Select lines in a diff or a file to add one." else "Loading…", color = DC.muted, modifier = Modifier.padding(24.dp))
            }
            groups.forEach { (state, list) ->
                item(key = "h-$state") { Section(state.replaceFirstChar { it.uppercase() } + "s".takeIf { state == "draft" }.orEmpty()) }
                items(list, key = { it.id }) { c ->
                    CommentCard(
                        c, actions = true,
                        onEdit = { dialog = Dialog.Edit(c) }, onReply = { dialog = Dialog.Reply(c) },
                        onDelete = { dialog = Dialog.Delete(c) },
                        onResolve = { rv.editComment(c.id, resolved = c.state != "resolved") },
                    )
                }
            }
        }
    }

    when (val d = dialog) {
        is Dialog.Edit -> TextDialog("Edit comment", d.c.body, "Save", onDismiss = { dialog = null }) { rv.editComment(d.c.id, body = it); dialog = null }
        is Dialog.Reply -> TextDialog("Reply", "", "Send reply", onDismiss = { dialog = null }) { rv.editComment(d.c.id, reply = it); dialog = null }
        is Dialog.Delete -> AlertDialog(
            onDismissRequest = { dialog = null },
            title = { Text("Delete this draft?") },
            confirmButton = { TextButton({ rv.deleteComment(d.c.id); dialog = null }) { Text("Delete", color = DC.err) } },
            dismissButton = { TextButton({ dialog = null }) { Text("Cancel") } },
            containerColor = DC.card,
        )
        is Dialog.Send -> AlertDialog(
            onDismissRequest = { dialog = null },
            title = { Text("Send ${d.ids.size} draft${if (d.ids.size == 1) "" else "s"}?") },
            text = { Text("They go to the agent as one message.") },
            confirmButton = { TextButton({ dialog = null; rv.sendDrafts(d.ids) {} }) { Text("Send") } },
            dismissButton = { TextButton({ dialog = null }) { Text("Cancel") } },
            containerColor = DC.card,
        )
        null -> Unit
    }
}

/** A small dialog with one multi-line text field. */
@Composable
internal fun TextDialog(title: String, initial: String, confirm: String, onDismiss: () -> Unit, singleLine: Boolean = false, onDone: (String) -> Unit) {
    var text by remember { mutableStateOf(initial) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(title) },
        text = {
            if (singleLine) OutlinedTextField(text, { text = it }, Modifier.fillMaxWidth(), singleLine = true)
            else OutlinedTextField(text, { text = it }, Modifier.fillMaxWidth(), minLines = 3, maxLines = 8)
        },
        confirmButton = { TextButton({ onDone(text.trim()) }, enabled = text.isNotBlank()) { Text(confirm) } },
        dismissButton = { TextButton(onDismiss) { Text("Cancel") } },
        containerColor = DC.card,
    )
}
