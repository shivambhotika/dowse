package com.dowsemac.companion

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.clickable
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SettingsScreen(
    macHost: String,
    isConnected: Boolean,
    serverUrl: String,
    fingerprint: String?,
    onRemoveVault: () -> Unit,
    onDisconnect: () -> Unit,
    onDone: () -> Unit
) {
    var showAdvanced by remember { mutableStateOf(false) }
    var showVaultConfirm by remember { mutableStateOf(false) }
    var showDisconnectConfirm by remember { mutableStateOf(false) }

    BackHandler(onBack = onDone)

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("Settings") },
                actions = {
                    TextButton(onClick = onDone) { Text("Done") }
                }
            )
        }
    ) { padding ->
        Column(
            modifier = Modifier.padding(padding).fillMaxSize().verticalScroll(androidx.compose.foundation.rememberScrollState()).padding(20.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp)
        ) {
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text("My Mac", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                Text(macHost, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold)
                Text(
                    if (isConnected) "Connected" else "Last seen earlier",
                    style = MaterialTheme.typography.bodySmall,
                    color = if (isConnected) oreTextColor() else MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
            HorizontalDivider()
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text("How It Works", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                Text(
                    "Your files stay on your Mac. Searches and questions go straight between this phone and your Mac over encrypted local Wi-Fi or Tailscale.",
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
            HorizontalDivider()
            OutlinedButton(
                onClick = { showVaultConfirm = true },
                modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp)
            ) {
                Text("Remove Saved Papers", color = MaterialTheme.colorScheme.error)
            }
            OutlinedButton(
                onClick = { showDisconnectConfirm = true },
                modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp)
            ) {
                Text("Disconnect", color = MaterialTheme.colorScheme.error)
            }
            HorizontalDivider()
            Text(
                if (showAdvanced) "Hide Advanced" else "Advanced",
                style = MaterialTheme.typography.labelLarge,
                color = oreTextColor(),
                modifier = Modifier.clickable { showAdvanced = !showAdvanced }.padding(vertical = 8.dp)
            )
            if (showAdvanced) {
                Text("Address: $serverUrl", style = MaterialTheme.typography.bodySmall, fontFamily = FontFamily.Monospace, color = MaterialTheme.colorScheme.onSurfaceVariant)
                if (!fingerprint.isNullOrBlank()) {
                    Text("Fingerprint: $fingerprint", style = MaterialTheme.typography.bodySmall, fontFamily = FontFamily.Monospace, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
        }
    }

    if (showVaultConfirm) {
        AlertDialog(
            onDismissRequest = { showVaultConfirm = false },
            title = { Text("Remove all papers in the Vault?") },
            text = { Text("Files on your Mac are not touched.") },
            confirmButton = {
                TextButton(onClick = { showVaultConfirm = false; onRemoveVault() }) {
                    Text("Remove", color = MaterialTheme.colorScheme.error)
                }
            },
            dismissButton = { TextButton(onClick = { showVaultConfirm = false }) { Text("Cancel") } }
        )
    }

    if (showDisconnectConfirm) {
        AlertDialog(
            onDismissRequest = { showDisconnectConfirm = false },
            title = { Text("Disconnect from $macHost?") },
            text = { Text("Papers in your Vault stay on this phone. You can see them again after you pair.") },
            confirmButton = {
                TextButton(onClick = { showDisconnectConfirm = false; onDisconnect() }) {
                    Text("Disconnect", color = MaterialTheme.colorScheme.error)
                }
            },
            dismissButton = {
                TextButton(onClick = { showDisconnectConfirm = false }) { Text("Cancel") }
            }
        )
    }
}
