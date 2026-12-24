package com.dowsemac.companion

import android.content.ClipData
import android.content.Context
import android.content.Intent
import androidx.compose.foundation.layout.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.core.content.FileProvider
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File

/** Opening, sharing and saving a file work the same from Home, Search and Ask. */
class FileActions(
    private val context: Context,
    private val scope: CoroutineScope,
    private val client: DowseApiClient,
    private val vault: VaultStore,
    private val onVaultChanged: () -> Unit
) {
    var working by mutableStateOf<String?>(null)
        private set
    var message by mutableStateOf<String?>(null)
    private var job: Job? = null

    fun open(fileID: String, fileName: String) = run("Opening $fileName…") {
        val file = client.downloadFile(fileID, fileName, DowseApiClient.sharedFilesDir(context.cacheDir))
        if (!show(context, file, share = false)) message = CANNOT_OPEN
    }

    fun share(fileID: String, fileName: String) = run("Getting $fileName…") {
        val file = client.downloadFile(fileID, fileName, DowseApiClient.sharedFilesDir(context.cacheDir))
        if (!show(context, file, share = true)) message = CANNOT_OPEN
    }

    fun saveToVault(fileID: String, fileName: String) = run("Saving $fileName…") {
        keep(fileID, fileName, client.fileCategory(fileID))
        message = "Saved to your Vault"
    }

    /** Saves each paper in turn. One that fails does not stop the others. */
    fun saveAllToVault(papers: List<SearchHit>) = run("Saving to this phone…") {
        val failed = mutableListOf<String>()
        var reason = ""
        for (paper in papers) {
            working = "Saving ${paper.fileName}…"
            try {
                keep(paper.fileID, paper.fileName, paper.category)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                failed += paper.fileName
                reason = plainReason(e)
            }
        }
        if (failed.isNotEmpty()) message = "Couldn’t save ${failed.joinToString()}. $reason"
    }

    fun cancel() {
        job?.cancel()
        working = null
    }

    private suspend fun keep(fileID: String, fileName: String, category: String) {
        val folder = File(context.cacheDir, "vault_incoming")
        try {
            val file = client.downloadFile(fileID, fileName, folder)
            withContext(Dispatchers.IO) { vault.save(file, fileID, fileName, category) }
        } finally {
            folder.deleteRecursively()
            onVaultChanged()
        }
    }

    private fun run(label: String, work: suspend () -> Unit) {
        job?.cancel()
        message = null
        working = label
        job = scope.launch {
            val mine = coroutineContext[Job]
            try {
                work()
            } catch (_: CancellationException) {
                // Cancelling is the user's choice, so it shows no error.
            } catch (e: Exception) {
                message = plainReason(e)
            } finally {
                if (job === mine) working = null
            }
        }
    }

    private fun plainReason(e: Exception): String =
        if (e is java.io.IOException && e.message?.contains("ENOSPC") == true) "This phone is full. Free some space and try again."
        else DowseApiClient.friendlyError(e)

    companion object {
        const val CANNOT_OPEN = "No app on this phone can open this file."

        fun show(context: Context, file: File, share: Boolean): Boolean = try {
            val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", file)
            val mime = context.contentResolver.getType(uri) ?: "application/octet-stream"
            val intent = if (share) {
                Intent(Intent.ACTION_SEND).setType(mime).putExtra(Intent.EXTRA_STREAM, uri)
            } else {
                Intent(Intent.ACTION_VIEW).setDataAndType(uri, mime)
            }
            intent.clipData = ClipData.newRawUri("", uri)
            intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            context.startActivity(
                Intent.createChooser(intent, if (share) "Share file" else "Open file")
                    .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            )
            true
        } catch (_: Exception) {
            false
        }
    }
}

/** One line above the tabs that says what is being fetched, or what went wrong. */
@Composable
fun FileActionBar(files: FileActions) {
    val text = files.working ?: files.message ?: return
    Surface(color = MaterialTheme.colorScheme.surfaceVariant) {
        Row(
            modifier = Modifier.fillMaxWidth().heightIn(min = 52.dp).padding(start = 16.dp, end = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            if (files.working != null) CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
            Text(text, style = MaterialTheme.typography.bodyMedium, maxLines = 3, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
            TextButton(onClick = { if (files.working != null) files.cancel() else files.message = null }) {
                Text(if (files.working != null) "Cancel" else "OK", color = oreTextColor())
            }
        }
    }
}

/** What a long press on any file offers. */
@Composable
fun FileMenu(expanded: Boolean, onDismiss: () -> Unit, files: FileActions, fileID: String, fileName: String) {
    DropdownMenu(expanded = expanded, onDismissRequest = onDismiss) {
        DropdownMenuItem(
            text = { Text("Share") },
            leadingIcon = { Icon(Icons.Outlined.Share, contentDescription = null) },
            onClick = { onDismiss(); files.share(fileID, fileName) }
        )
        DropdownMenuItem(
            text = { Text("Save to Vault") },
            leadingIcon = { Icon(Icons.Outlined.Lock, contentDescription = null) },
            onClick = { onDismiss(); files.saveToVault(fileID, fileName) }
        )
    }
}

@Composable
fun FileBadge(fileName: String) {
    Surface(color = MaterialTheme.colorScheme.surfaceVariant, shape = MaterialTheme.shapes.small, modifier = Modifier.size(40.dp)) {
        Box(contentAlignment = Alignment.Center) {
            Icon(fileIcon(fileName), contentDescription = null, tint = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.size(20.dp))
        }
    }
}

fun fileIcon(name: String): ImageVector = when (name.substringAfterLast('.', "").lowercase()) {
    "pdf" -> Icons.Outlined.PictureAsPdf
    "png", "jpg", "jpeg", "heic", "webp" -> Icons.Outlined.Image
    "swift", "kt", "py", "js", "ts", "json" -> Icons.Outlined.Code
    else -> Icons.Outlined.Description
}
