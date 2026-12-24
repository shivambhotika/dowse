package com.dowsemac.companion

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp

@OptIn(ExperimentalFoundationApi::class)
@Composable
fun SearchScreen(
    client: DowseApiClient,
    vm: DowseViewModel,
    files: FileActions
) {
    val focus = remember { FocusRequester() }
    LaunchedEffect(vm.focusSearch) {
        if (vm.focusSearch) {
            focus.requestFocus()
            vm.focusSearch = false
        }
    }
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

    Column(modifier = Modifier.fillMaxSize()) {
        Row(
            modifier = Modifier.fillMaxWidth().padding(start = 20.dp, end = 8.dp, top = 12.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text("Search", style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.Bold, modifier = Modifier.weight(1f))
        }

        TextField(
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
            shape = CircleShape,
            colors = TextFieldDefaults.colors(
                focusedContainerColor = MaterialTheme.colorScheme.surfaceVariant,
                unfocusedContainerColor = MaterialTheme.colorScheme.surfaceVariant,
                focusedIndicatorColor = Color.Transparent,
                unfocusedIndicatorColor = Color.Transparent
            ),
            modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp).focusRequester(focus)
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
                        SearchHitRow(hit, files)
                    }
                }
            }
            else -> {
                LazyColumn(modifier = Modifier.fillMaxSize()) {
                    item {
                        Text(
                            "Recent",
                            style = MaterialTheme.typography.labelMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.padding(horizontal = 16.dp, vertical = 10.dp)
                        )
                    }
                    items(vm.recentFiles, key = { "rec-${it.fileID}" }) { hit ->
                        SearchHitRow(hit, files)
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun SearchHitRow(hit: SearchHit, files: FileActions) {
    var menu by remember { mutableStateOf(false) }
    Box {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .combinedClickable(onClick = { files.open(hit.fileID, hit.fileName) }, onLongClickLabel = "More", onLongClick = { menu = true })
                .padding(horizontal = 20.dp, vertical = 12.dp),
            verticalAlignment = Alignment.Top,
            horizontalArrangement = Arrangement.spacedBy(14.dp)
        ) {
            FileBadge(hit.fileName)
            Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(hit.fileName, style = MaterialTheme.typography.bodyLarge, fontWeight = FontWeight.Medium, maxLines = 2, overflow = TextOverflow.Ellipsis)
                if (hit.snippet.isNotBlank()) {
                    Text(hit.snippet, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 2, overflow = TextOverflow.Ellipsis)
                }
                val meta = listOfNotNull(
                    friendlyLocation(hit.path),
                    hit.pageNumber?.let { "Page $it" },
                    "In iCloud".takeIf { hit.isICloudOffloaded }
                ).joinToString(" · ")
                Text(meta, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
        FileMenu(menu, { menu = false }, files, hit.fileID, hit.fileName)
    }
}
