package com.dowsemac.companion

import android.app.Activity
import android.app.KeyguardManager
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

@Composable
fun VaultScreen(client: DowseApiClient, vm: DowseViewModel, vault: VaultStore, files: FileActions) {
    if (vm.vaultUnlocked) OpenVault(client, vm, vault, files) else LockedVault(vm, vault)
}

@Suppress("DEPRECATION") // The system screen works on every Android version Dowse supports.
@Composable
private fun LockedVault(vm: DowseViewModel, vault: VaultStore) {
    val context = LocalContext.current
    var notice by remember { mutableStateOf<String?>(null) }
    val unlock = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
        if (result.resultCode == Activity.RESULT_OK) {
            vm.vaultUnlocked = true
            vm.loadVault(vault)
        }
    }
    Column(
        Modifier.fillMaxSize().padding(32.dp),
        horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(14.dp, Alignment.CenterVertically)
    ) {
        Icon(Icons.Outlined.Lock, contentDescription = null, modifier = Modifier.size(44.dp), tint = oreTextColor())
        Text("Vault", style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.Bold)
        Text("Your most important papers, locked on this phone. They open even with no internet.",
            style = MaterialTheme.typography.bodyLarge, color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center)
        Button(modifier = Modifier.padding(top = 8.dp).heightIn(min = 52.dp).widthIn(min = 200.dp), onClick = {
            val intent = context.getSystemService(KeyguardManager::class.java)
                .createConfirmDeviceCredentialIntent("Open your Vault", "Use your fingerprint, face or screen lock.")
            if (intent == null) notice = "Set a screen lock in your phone’s Settings first. The Vault uses it to keep your papers private."
            else unlock.launch(intent)
        }) { Text("Unlock") }
        notice?.let { Text(it, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.error, textAlign = TextAlign.Center) }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun OpenVault(client: DowseApiClient, vm: DowseViewModel, vault: VaultStore, files: FileActions) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var choosing by remember { mutableStateOf(false) }
    var removing by remember { mutableStateOf<VaultItem?>(null) }

    Column(Modifier.fillMaxSize()) {
        Row(Modifier.fillMaxWidth().padding(start = 20.dp, end = 8.dp, top = 12.dp), verticalAlignment = Alignment.CenterVertically) {
            Text("Vault", style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.Bold, modifier = Modifier.weight(1f))
            IconButton(onClick = { choosing = true }) { Icon(Icons.Outlined.Add, contentDescription = "Add papers") }
            IconButton(onClick = { vm.lockVault() }) { Icon(Icons.Outlined.Lock, contentDescription = "Lock the Vault") }
        }
        val papers = vm.vaultItems
        when {
            vm.vaultError != null -> Text(vm.vaultError!!, color = MaterialTheme.colorScheme.error, modifier = Modifier.padding(20.dp))
            papers.isEmpty() -> Column(
                Modifier.fillMaxSize().padding(32.dp), horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(12.dp, Alignment.CenterVertically)
            ) {
                Text("No papers yet", style = MaterialTheme.typography.titleLarge)
                Text("Choose the papers you may need when your Mac is not near, like your ID or insurance.",
                    color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center)
                Button(onClick = { choosing = true }) { Text("Choose Papers") }
            }
            else -> Column(Modifier.verticalScroll(rememberScrollState()).padding(horizontal = 16.dp, vertical = 12.dp)) {
                // Cards lie over each other like papers in a wallet. The last one shows in full.
                Column(verticalArrangement = Arrangement.spacedBy((-92).dp)) {
                    papers.sortedBy { PaperKind.of(it.category, it.fileName).ordinal }.forEach { item ->
                        PaperCard(item, onRemove = { removing = item }) {
                            scope.launch {
                                val copy = withContext(Dispatchers.IO) { runCatching { vault.openCopy(item, context.cacheDir) }.getOrNull() }
                                if (copy == null) files.message = "This copy is damaged. Remove it and save it again."
                                else if (!FileActions.show(context, copy, share = false)) files.message = FileActions.CANNOT_OPEN
                            }
                        }
                    }
                }
                Text("${if (papers.size == 1) "1 paper" else "${papers.size} papers"} saved on this phone. They open even with no internet.",
                    style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(horizontal = 4.dp, vertical = 20.dp))
            }
        }
    }

    removing?.let { item ->
        AlertDialog(
            onDismissRequest = { removing = null },
            title = { Text("Remove from this phone?") },
            text = { Text("${item.fileName} stays on your Mac.") },
            confirmButton = { TextButton(onClick = { removing = null; vm.removeFromVault(item, vault) }) { Text("Remove", color = MaterialTheme.colorScheme.error) } },
            dismissButton = { TextButton(onClick = { removing = null }) { Text("Cancel") } }
        )
    }
    if (choosing) PaperPicker(client, papersInVault = vm.vaultItems.map { it.fileID }.toSet(), onDismiss = { choosing = false }) {
        choosing = false
        files.saveAllToVault(it)
    }
}

@Composable
private fun PaperCard(item: VaultItem, onRemove: () -> Unit, onOpen: () -> Unit) {
    val kind = PaperKind.of(item.category, item.fileName)
    val shape = RoundedCornerShape(20.dp)
    Surface(
        color = Color(kind.color), contentColor = Color.White, shape = shape,
        border = BorderStroke(1.dp, Color.White.copy(alpha = 0.16f)),
        modifier = Modifier.fillMaxWidth().height(164.dp).clip(shape).clickable(onClick = onOpen)
    ) {
        Column(Modifier.padding(start = 18.dp, top = 6.dp, bottom = 16.dp, end = 4.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(DueWords.title(item.fileName), style = MaterialTheme.typography.titleMedium, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                IconButton(onClick = onRemove) { Icon(Icons.Outlined.DeleteOutline, contentDescription = "Remove ${item.fileName} from this phone") }
            }
            Text(kind.label, style = MaterialTheme.typography.bodyMedium, color = Color.White.copy(alpha = 0.85f), modifier = Modifier.offset(y = (-8).dp))
            Spacer(Modifier.weight(1f))
            Text("Saved ${DueWords.changed(item.savedAt / 1000.0)}", style = MaterialTheme.typography.bodyMedium, color = Color.White.copy(alpha = 0.85f))
        }
    }
}

/** Suggested papers from the Mac. Nothing is ticked until the person ticks it. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun PaperPicker(client: DowseApiClient, papersInVault: Set<String>, onDismiss: () -> Unit, onSave: (List<SearchHit>) -> Unit) {
    var choices by remember { mutableStateOf<List<SearchHit>?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var ticked by remember { mutableStateOf(setOf<String>()) }
    var attempt by remember { mutableIntStateOf(0) }
    LaunchedEffect(attempt) {
        error = null
        try {
            choices = client.essentials().filter { it.fileID !in papersInVault }
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (e: Exception) {
            error = DowseApiClient.friendlyError(e)
        }
    }
    ModalBottomSheet(onDismissRequest = onDismiss) {
        Text("Choose papers to keep", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(horizontal = 20.dp))
        Text("To add any other file, hold it in Search and pick Save to Vault.", style = MaterialTheme.typography.bodyMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(horizontal = 20.dp, vertical = 8.dp))
        val list = choices
        when {
            error != null -> Column(Modifier.padding(20.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(error!!)
                TextButton(onClick = { attempt++ }) { Text("Try Again", color = oreTextColor()) }
            }
            list == null -> Box(Modifier.fillMaxWidth().padding(32.dp), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
            list.isEmpty() -> Text("No other important papers found on your Mac.", modifier = Modifier.padding(20.dp))
            else -> LazyColumn(Modifier.weight(1f, fill = false)) {
                items(list, key = { it.fileID }) { paper ->
                    val on = paper.fileID in ticked
                    Row(
                        Modifier.fillMaxWidth().clickable { ticked = if (on) ticked - paper.fileID else ticked + paper.fileID }.heightIn(min = 60.dp).padding(horizontal = 12.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Checkbox(checked = on, onCheckedChange = null, modifier = Modifier.padding(12.dp))
                        Column(Modifier.weight(1f)) {
                            Text(paper.fileName, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            Text(PaperKind.of(paper.category, paper.fileName).label, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    }
                }
            }
        }
        Button(
            enabled = ticked.isNotEmpty(), onClick = { onSave(list.orEmpty().filter { it.fileID in ticked }) },
            modifier = Modifier.fillMaxWidth().padding(20.dp).heightIn(min = 52.dp)
        ) { Text(if (ticked.isEmpty()) "Save to This Phone" else "Save ${ticked.size} to This Phone") }
    }
}
