package com.dowsemac.companion

import android.content.Intent
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.core.content.FileProvider
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import java.io.File

@OptIn(ExperimentalFoundationApi::class)
@Composable
fun SearchScreen(
    client: DowseApiClient,
    vm: DowseViewModel,
    onOpenSettings: () -> Unit
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var downloadJob by remember { mutableStateOf<Job?>(null) }
    var downloadingName by remember { mutableStateOf<String?>(null) }
    var openError by remember { mutableStateOf<String?>(null) }

    val filters = listOf(
        "all" to "All",
        "pdf" to "PDFs",
        "doc" to "Documents",
        "img" to "Images",
        "code" to "Code"
    )

    LaunchedEffect(Unit) {
        if (vm.recentFiles.isEmpty() && vm.results.isEmpty()) {
            vm.loadIdle(client)
        }
    }

    fun openOrShare(fileID: String, fileName: String, shareOnly: Boolean) {
        downloadJob?.cancel()
        openError = null
        downloadingName = fileName
        downloadJob = scope.launch {
            try {
                val out = client.downloadFile(fileID, fileName, File(context.cacheDir, "shared_files"))
                try {
                    val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", out)
                    val intent = if (shareOnly) {
                        Intent(Intent.ACTION_SEND).apply {
                            type = context.contentResolver.getType(uri) ?: "*/*"
                            putExtra(Intent.EXTRA_STREAM, uri)
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        }
                    } else {
                        Intent(Intent.ACTION_VIEW).apply {
                            setDataAndType(uri, context.contentResolver.getType(uri) ?: "*/*")
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        }
                    }
                    context.startActivity(Intent.createChooser(intent, if (shareOnly) "Share file" else "Open file"))
                } catch (_: Exception) {
                    openError = "This file couldn't be opened on this phone."
                }
            } catch (_: kotlinx.coroutines.CancellationException) {
                // Cancelling must not show an error (Bug 15).
            } catch (e: Exception) {
                openError = DowseApiClient.friendlyError(e)
            } finally {
                downloadingName = null
            }
        }
    }

    Column(modifier = Modifier.fillMaxSize()) {
        Row(
            modifier = Modifier.fillMaxWidth().padding(start = 16.dp, end = 8.dp, top = 8.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text("Search", style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.Bold, modifier = Modifier.weight(1f))
            IconButton(onClick = onOpenSettings) {
                Icon(Icons.Outlined.Settings, contentDescription = "Settings")
            }
        }

        OutlinedTextField(
            value = vm.query,
            onValueChange = { vm.onQueryChange(it, client) },
            placeholder = { Text("Search your Mac") },
            leadingIcon = { Icon(Icons.Outlined.Search, contentDescription = null) },
            trailingIcon = {
                if (vm.query.isNotEmpty()) {
                    IconButton(onClick = { vm.onQueryChange("", client) }) {
                        Icon(Icons.Outlined.Close, contentDescription = "Clear search")
                    }
                }
            },
            singleLine = true,
            modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp)
        )

        Row(
            modifier = Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = 16.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            filters.forEach { (id, label) ->
                FilterChip(
                    selected = vm.selectedKind == id,
                    onClick = { vm.selectKind(id, client) },
                    label = { Text(label) }
                )
            }
        }

        if (downloadingName != null) {
            Surface(color = MaterialTheme.colorScheme.surfaceVariant, modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp), shape = MaterialTheme.shapes.small) {
                Row(
                    modifier = Modifier.padding(horizontal = 12.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    CircularProgressIndicator(modifier = Modifier.size(18.dp), strokeWidth = 2.dp)
                    Text("Opening $downloadingName…", style = MaterialTheme.typography.bodySmall, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                    TextButton(onClick = { downloadJob?.cancel(); downloadingName = null }) { Text("Cancel") }
                }
            }
        }

        if (openError != null) {
            Text(openError!!, color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall, modifier = Modifier.padding(horizontal = 16.dp, vertical = 4.dp))
        }

        if (vm.searchError != null && (vm.results.isNotEmpty() || vm.recentFiles.isNotEmpty())) {
            Surface(color = MaterialTheme.colorScheme.surfaceVariant, modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp), shape = MaterialTheme.shapes.small) {
                Row(modifier = Modifier.padding(horizontal = 12.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                    Icon(Icons.Outlined.WifiOff, contentDescription = null, modifier = Modifier.size(18.dp))
                    Spacer(Modifier.width(8.dp))
                    Text(vm.searchError!!, style = MaterialTheme.typography.bodySmall, modifier = Modifier.weight(1f))
                    TextButton(onClick = { vm.runSearch(client) }) { Text("Retry") }
                }
            }
        }

        HorizontalDivider(modifier = Modifier.padding(top = 4.dp))

        when {
            vm.isSearching && vm.results.isEmpty() && vm.recentFiles.isEmpty() -> {
                Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                    CircularProgressIndicator()
                }
            }
            vm.searchError != null && vm.results.isEmpty() && vm.recentFiles.isEmpty() -> {
                Box(Modifier.fillMaxSize().padding(24.dp), contentAlignment = Alignment.Center) {
                    Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(10.dp)) {
                        Icon(Icons.Outlined.WifiOff, contentDescription = null, modifier = Modifier.size(36.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
                        Text(vm.searchError!!, style = MaterialTheme.typography.bodyMedium)
                        Button(onClick = { vm.runSearch(client) }) { Text("Try Again") }
                    }
                }
            }
            vm.query.isNotBlank() && vm.results.isEmpty() && !vm.isSearching -> {
                Box(Modifier.fillMaxSize().padding(24.dp), contentAlignment = Alignment.Center) {
                    Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Icon(Icons.Outlined.Search, contentDescription = null, modifier = Modifier.size(36.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
                        Text("No results for “${vm.query.trim()}”", style = MaterialTheme.typography.bodyMedium)
                        TextButton(onClick = { vm.onQueryChange("", client) }) { Text("Clear Search") }
                    }
                }
            }
            vm.query.isNotBlank() -> {
                LazyColumn(modifier = Modifier.fillMaxSize()) {
                    items(vm.results, key = { "${it.fileID}:${it.pageNumber ?: 0}" }) { hit ->
                        SearchHitRow(
                            hit = hit,
                            onTap = { openOrShare(hit.fileID, hit.fileName, shareOnly = false) },
                            onLongPress = { openOrShare(hit.fileID, hit.fileName, shareOnly = true) }
                        )
                        HorizontalDivider()
                    }
                }
            }
            else -> {
                LazyColumn(modifier = Modifier.fillMaxSize()) {
                    if (vm.comingUp.isNotEmpty()) {
                        item {
                            Text(
                                "Coming Up",
                                style = MaterialTheme.typography.labelMedium,
                                color = oreTextColor(),
                                modifier = Modifier.padding(horizontal = 16.dp, vertical = 10.dp)
                            )
                        }
                        items(vm.comingUp, key = { it.id }) { item ->
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .combinedClickable(
                                        onClick = { openOrShare(item.fileID, item.fileName, shareOnly = false) },
                                        onLongClick = { openOrShare(item.fileID, item.fileName, shareOnly = true) }
                                    )
                                    .padding(horizontal = 16.dp, vertical = 12.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(12.dp)
                            ) {
                                Icon(Icons.Outlined.CalendarToday, contentDescription = null, tint = oreTextColor(), modifier = Modifier.size(20.dp))
                                Column(modifier = Modifier.weight(1f)) {
                                    Text(item.fileName, style = MaterialTheme.typography.bodyLarge, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                    Text("${item.kindLabel} · ${item.displayDate}", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                }
                            }
                            HorizontalDivider()
                        }
                    }
                    item {
                        Text(
                            "Recent",
                            style = MaterialTheme.typography.labelMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.padding(horizontal = 16.dp, vertical = 10.dp)
                        )
                    }
                    items(vm.recentFiles, key = { "rec-${it.fileID}" }) { hit ->
                        SearchHitRow(
                            hit = hit,
                            onTap = { openOrShare(hit.fileID, hit.fileName, shareOnly = false) },
                            onLongPress = { openOrShare(hit.fileID, hit.fileName, shareOnly = true) }
                        )
                        HorizontalDivider()
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun SearchHitRow(hit: SearchHit, onTap: () -> Unit, onLongPress: () -> Unit) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .combinedClickable(onClick = onTap, onLongClick = onLongPress)
            .padding(horizontal = 16.dp, vertical = 12.dp),
        verticalAlignment = Alignment.Top,
        horizontalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        Icon(fileIcon(hit.fileName), contentDescription = null, tint = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(top = 2.dp).size(22.dp))
        Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(hit.fileName, style = MaterialTheme.typography.bodyLarge, fontWeight = FontWeight.Medium, maxLines = 2, overflow = TextOverflow.Ellipsis)
            if (hit.snippet.isNotBlank()) {
                Text(hit.snippet, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 2, overflow = TextOverflow.Ellipsis)
            }
            val meta = buildString {
                append(friendlyLocation(hit.path))
                if (hit.pageNumber != null) append(" · Page ${hit.pageNumber}")
                if (hit.isICloudOffloaded) append(" · In iCloud")
            }
            Text(meta, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    }
}

private fun fileIcon(name: String): ImageVector = when (name.substringAfterLast('.', "").lowercase()) {
    "pdf" -> Icons.Outlined.PictureAsPdf
    "png", "jpg", "jpeg", "heic" -> Icons.Outlined.Image
    "swift", "kt", "py", "js", "ts", "json" -> Icons.Outlined.Code
    else -> Icons.Outlined.Description
}
