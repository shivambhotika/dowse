package com.dowsemac.companion

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.Send
import androidx.compose.material.icons.outlined.Description
import androidx.compose.material3.*
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import java.io.File

@Composable
fun AskScreen(
    client: DowseApiClient,
    vm: DowseViewModel,
    files: FileActions
) {
    val examples = listOf(
        "When does my lease renew?",
        "What bills are due this month?",
        "Summarize my latest receipt"
    )

    Column(modifier = Modifier.fillMaxSize().imePadding()) {
        Row(
            modifier = Modifier.fillMaxWidth().padding(start = 20.dp, end = 8.dp, top = 12.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text("Ask", style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.Bold, modifier = Modifier.weight(1f))
            if (vm.askHistory.isNotEmpty()) {
                TextButton(onClick = { vm.clearAskHistory() }) { Text("Clear") }
            }
        }
        HorizontalDivider()

        if (vm.askHistory.isEmpty() && !vm.isAsking && vm.askError == null) {
            Column(modifier = Modifier.weight(1f).padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Text("Ask about anything in your files. Every answer shows where it came from.", style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                examples.forEach { ex ->
                    Surface(
                        color = MaterialTheme.colorScheme.surfaceVariant,
                        shape = MaterialTheme.shapes.medium,
                        modifier = Modifier.fillMaxWidth().clickable { vm.submitAsk(client, ex) }
                    ) {
                        Text(ex, modifier = Modifier.padding(14.dp), style = MaterialTheme.typography.bodyLarge)
                    }
                }
            }
        } else {
            LazyColumn(
                modifier = Modifier.weight(1f).fillMaxWidth(),
                contentPadding = PaddingValues(16.dp),
                verticalArrangement = Arrangement.spacedBy(18.dp)
            ) {
                items(vm.askHistory) { turn ->
                    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text(turn.question, style = MaterialTheme.typography.titleSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        if (turn.answer.text.contains("••••")) {
                            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                                Text("Dowse doesn't keep passwords. Open the file to see it.", style = MaterialTheme.typography.bodyLarge)
                                val firstSource = turn.answer.sources.firstOrNull { it.fileID.isNotBlank() }
                                if (firstSource != null) {
                                    Button(onClick = { files.open(firstSource.fileID, firstSource.fileName) }) {
                                        Text("Open File")
                                    }
                                }
                            }
                        } else {
                            Text(turn.answer.text, style = MaterialTheme.typography.bodyLarge)
                        }
                        if (turn.answer.sources.isNotEmpty()) {
                            Text("Sources", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            turn.answer.sources.forEach { src ->
                                Surface(
                                    color = MaterialTheme.colorScheme.surfaceVariant,
                                    shape = MaterialTheme.shapes.small,
                                    modifier = Modifier.fillMaxWidth().clickable {
                                        if (src.fileID.isBlank()) files.message = "This source is missing a file ID."
                                        else files.open(src.fileID, src.fileName)
                                    }
                                ) {
                                    Column(modifier = Modifier.padding(10.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                                        Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                                            Text("[${src.index}]", color = oreTextColor(), fontWeight = FontWeight.Bold, style = MaterialTheme.typography.labelMedium)
                                            Text(src.fileName, fontWeight = FontWeight.Medium, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                                            if (src.pageNumber != null) {
                                                Text("p. ${src.pageNumber}", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                            }
                                        }
                                        if (src.passage.isNotBlank()) {
                                            Text(src.passage, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 3, overflow = TextOverflow.Ellipsis)
                                        }
                                    }
                                }
                            }
                        } else if (turn.answer.closestFiles.isNotEmpty()) {
                            Text("Closest files", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            turn.answer.closestFiles.forEach { name ->
                                Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                                    Icon(Icons.Outlined.Description, contentDescription = null, modifier = Modifier.size(16.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
                                    Text(name, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                }
                            }
                        }
                        HorizontalDivider(modifier = Modifier.padding(top = 6.dp))
                    }
                }
                if (vm.isAsking) {
                    item {
                        Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                            CircularProgressIndicator(modifier = Modifier.size(18.dp), strokeWidth = 2.dp)
                            Text("Reading your files…", style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    }
                }
                if (vm.askError != null) {
                    item {
                        Text(vm.askError!!, color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodyMedium)
                    }
                }
            }
        }

        HorizontalDivider()
        Row(
            modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            OutlinedTextField(
                value = vm.askInput,
                onValueChange = { vm.askInput = it },
                placeholder = { Text("Ask a question…") },
                singleLine = true,
                modifier = Modifier.weight(1f)
            )
            IconButton(
                onClick = { vm.submitAsk(client) },
                enabled = vm.askInput.isNotBlank() && !vm.isAsking
            ) {
                Icon(Icons.AutoMirrored.Outlined.Send, contentDescription = "Send question", tint = if (vm.askInput.isNotBlank() && !vm.isAsking) oreTextColor() else MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
    }
}
