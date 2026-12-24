package com.dowsemac.companion

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowForward
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.temporal.ChronoUnit

/** Turns dates from the Mac into the words people use. */
object DueWords {
    fun title(fileName: String): String = fileName.substringBeforeLast('.', fileName)

    fun countdown(isoDate: String, today: LocalDate = LocalDate.now()): String? {
        val date = runCatching { LocalDate.parse(isoDate.take(10)) }.getOrNull() ?: return null
        val days = ChronoUnit.DAYS.between(today, date)
        return when {
            days < -1 -> "${-days} days late"
            days == -1L -> "1 day late"
            days == 0L -> "Today"
            days == 1L -> "Tomorrow"
            days < 90 -> "$days days"
            days < 730 -> "${days / 30} months"
            else -> "${days / 365} years"
        }
    }

    fun sentence(item: ComingUpItem): String =
        if (item.kind == "payment_due") "Pay by ${item.displayDate}" else "${item.kindLabel} ${item.displayDate}"

    fun changed(epochSeconds: Double, today: LocalDate = LocalDate.now()): String {
        if (epochSeconds <= 0) return ""
        val date = Instant.ofEpochSecond(epochSeconds.toLong()).atZone(ZoneId.systemDefault()).toLocalDate()
        return when {
            date == today -> "Today"
            date == today.minusDays(1) -> "Yesterday"
            date.year == today.year -> date.format(DateTimeFormatter.ofPattern("d MMM"))
            else -> date.format(DateTimeFormatter.ofPattern("d MMM yyyy"))
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun HomeScreen(client: DowseApiClient, vm: DowseViewModel, files: FileActions, onSearch: () -> Unit, onOpenSettings: () -> Unit) {
    LaunchedEffect(Unit) { if (!vm.homeLoaded) vm.loadHome(client) }

    LazyColumn(modifier = Modifier.fillMaxSize(), contentPadding = PaddingValues(bottom = 24.dp)) {
        item { SearchPill(onSearch, onOpenSettings) }
        vm.homeError?.let { error -> item { OfflineNotice(error) { vm.loadHome(client) } } }

        val next = vm.comingUp.firstOrNull()
        if (next != null) {
            item { UpNextCard(next) { files.open(next.fileID, next.fileName) } }
            items(vm.comingUp.drop(1).take(3), key = { "due-${it.id}" }) { item ->
                Row(
                    modifier = Modifier.fillMaxWidth().clickable { files.open(item.fileID, item.fileName) }.heightIn(min = 64.dp).padding(horizontal = 20.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Column(Modifier.weight(1f)) {
                        Text(DueWords.title(item.fileName), style = MaterialTheme.typography.bodyLarge, fontWeight = FontWeight.Medium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        Text(DueWords.sentence(item), style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                    Text(DueWords.countdown(item.isoDate).orEmpty(), style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                HorizontalDivider(Modifier.padding(horizontal = 20.dp))
            }
        } else if (vm.homeLoaded && vm.homeError == null) {
            item {
                Text("Nothing is due soon. When a file on your Mac has a date in it, you will see it here.",
                    style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(horizontal = 20.dp, vertical = 12.dp))
            }
        }

        if (vm.collections.isNotEmpty()) {
            item { SectionTitle("Collections") }
            items(vm.collections, key = { "col-${it.id}" }) { collection ->
                Row(
                    modifier = Modifier.fillMaxWidth().clickable { vm.openCollection(collection, client) }.heightIn(min = 52.dp).padding(horizontal = 20.dp),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)
                ) {
                    Box(Modifier.width(40.dp), contentAlignment = Alignment.Center) {
                        Icon(Icons.Outlined.Inventory2, contentDescription = null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                    Text(collection.name, style = MaterialTheme.typography.bodyLarge, modifier = Modifier.weight(1f))
                    Text("${collection.fileCount}", style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
        }

        if (vm.homeRecent.isNotEmpty()) {
            item { SectionTitle("Recent on your Mac") }
            items(vm.homeRecent.take(8), key = { "home-${it.fileID}" }) { HomeFileRow(it, files) }
        }
        if (!vm.homeLoaded) {
            item { Box(Modifier.fillMaxWidth().padding(top = 80.dp), contentAlignment = Alignment.Center) { CircularProgressIndicator() } }
        }
    }

    vm.openCollection?.let { collection ->
        ModalBottomSheet(onDismissRequest = { vm.openCollection = null }) {
            SectionTitle(collection.name)
            when {
                vm.collectionError != null -> Text(vm.collectionError!!, modifier = Modifier.padding(20.dp))
                vm.collectionItems == null -> Box(Modifier.fillMaxWidth().padding(32.dp), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
                vm.collectionItems!!.isEmpty() -> Text("No files yet. Add files to this collection on your Mac.", modifier = Modifier.padding(20.dp))
                else -> LazyColumn { items(vm.collectionItems!!, key = { it.fileID }) { HomeFileRow(it, files) } }
            }
            Spacer(Modifier.height(24.dp))
        }
    }
}

@Composable
private fun SearchPill(onSearch: () -> Unit, onOpenSettings: () -> Unit) {
    Surface(color = MaterialTheme.colorScheme.surfaceVariant, shape = CircleShape, modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp)) {
        Row(
            modifier = Modifier.clickable(onClickLabel = "Search your Mac", onClick = onSearch).height(56.dp).padding(start = 18.dp, end = 4.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            Icon(Icons.Outlined.Search, contentDescription = null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
            Text("Search your Mac", style = MaterialTheme.typography.bodyLarge, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.weight(1f))
            IconButton(onClick = onOpenSettings) { Icon(Icons.Outlined.Settings, contentDescription = "Settings") }
        }
    }
}

@Composable
private fun UpNextCard(item: ComingUpItem, onOpen: () -> Unit) {
    Surface(
        color = DowseColors.OreFillDark, contentColor = DowseColors.OnOre, shape = RoundedCornerShape(24.dp),
        modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp).clip(RoundedCornerShape(24.dp)).clickable(onClick = onOpen)
    ) {
        Column(Modifier.padding(20.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(DueWords.title(item.fileName), style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
            Text(DueWords.countdown(item.isoDate) ?: item.displayDate, fontSize = 48.sp, lineHeight = 54.sp, fontWeight = FontWeight.Bold, maxLines = 1)
            Text(DueWords.sentence(item), style = MaterialTheme.typography.bodyMedium)
            Row(Modifier.padding(top = 14.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(if (item.pageNumber != null) "Open the file, page ${item.pageNumber}" else "Open the file", style = MaterialTheme.typography.labelLarge)
                Icon(Icons.AutoMirrored.Outlined.ArrowForward, contentDescription = null, modifier = Modifier.size(18.dp))
            }
        }
    }
}

@Composable
private fun OfflineNotice(message: String, onRetry: () -> Unit) {
    Column(Modifier.padding(horizontal = 20.dp, vertical = 12.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Text("Can’t reach your Mac", style = MaterialTheme.typography.titleMedium)
        Text(message, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
        Text("Papers saved in your Vault still open.", style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
        Button(onClick = onRetry) { Text("Try Again") }
    }
}

@Composable
fun SectionTitle(text: String) {
    Text(text, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold,
        modifier = Modifier.padding(start = 20.dp, end = 20.dp, top = 24.dp, bottom = 6.dp).semantics { heading() })
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
fun HomeFileRow(hit: SearchHit, files: FileActions) {
    var menu by remember { mutableStateOf(false) }
    Box {
        Row(
            modifier = Modifier.fillMaxWidth()
                .combinedClickable(onClick = { files.open(hit.fileID, hit.fileName) }, onLongClickLabel = "More", onLongClick = { menu = true })
                .heightIn(min = 64.dp).padding(horizontal = 20.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)
        ) {
            FileBadge(hit.fileName)
            Column(Modifier.weight(1f)) {
                Text(hit.fileName, style = MaterialTheme.typography.bodyLarge, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(listOf(DueWords.changed(hit.modifiedAt), friendlyLocation(hit.path)).filter { it.isNotEmpty() }.joinToString(", "),
                    style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
        FileMenu(menu, { menu = false }, files, hit.fileID, hit.fileName)
    }
}
