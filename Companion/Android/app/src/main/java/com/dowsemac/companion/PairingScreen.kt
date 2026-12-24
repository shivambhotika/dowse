package com.dowsemac.companion

import android.Manifest
import android.content.pm.PackageManager
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.LaptopMac
import androidx.compose.material.icons.outlined.Search
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import kotlinx.coroutines.launch

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PairingScreen(
    client: DowseApiClient,
    vm: DowseViewModel,
    onPaired: (host: String, token: String, fingerprint: String) -> Unit,
    onPairingLink: (ParsedPairingLink) -> Unit
) {
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    var address by remember { mutableStateOf(vm.pairingAddress) }
    var code by remember { mutableStateOf(vm.pairingCode) }
    var fetchedFingerprint by remember { mutableStateOf(vm.pairingFingerprint) }
    var isWorking by remember { mutableStateOf(false) }
    var errorText by remember { mutableStateOf<String?>(null) }
    var showScanner by remember { mutableStateOf(false) }
    var scannerMessage by remember { mutableStateOf<String?>(null) }
    var cameraMessage by remember { mutableStateOf<String?>(null) }

    val cameraPermissionLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { granted ->
        if (granted) {
            cameraMessage = null
            showScanner = true
        } else {
            showScanner = false
            cameraMessage = "Camera access is off. You can still enter the code instead."
        }
    }

    fun openScanner() {
        cameraMessage = null
        errorText = null
        if (ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED) {
            showScanner = true
        } else {
            // Ask for camera permission only when the user taps Scan QR Code.
            cameraPermissionLauncher.launch(Manifest.permission.CAMERA)
        }
    }

    Scaffold { padding ->
        if (showScanner) {
            QrScannerScreen(
                onScanned = { raw ->
                    val parsed = PairingLinkParser.parse(raw)
                    if (parsed != null) {
                        showScanner = false
                        scannerMessage = null
                        onPairingLink(parsed)
                    } else {
                        scannerMessage = "That QR code isn't a Dowse pairing code."
                    }
                },
                onClose = {
                    showScanner = false
                    scannerMessage = null
                },
                onCameraError = { msg ->
                    showScanner = false
                    cameraMessage = msg
                },
                hint = scannerMessage
            )
        } else if (!vm.pairingShowManual) {
            Column(
                modifier = Modifier
                    .padding(padding)
                    .padding(horizontal = 24.dp, vertical = 32.dp)
                    .fillMaxSize(),
                horizontalAlignment = Alignment.CenterHorizontally
            ) {
                Spacer(Modifier.weight(1f))
                Icon(
                    imageVector = Icons.Outlined.Search,
                    contentDescription = null,
                    tint = oreTextColor(),
                    modifier = Modifier.size(56.dp)
                )
                Spacer(Modifier.height(16.dp))
                Text(
                    "Find anything on your Mac, from your phone.",
                    style = MaterialTheme.typography.headlineSmall,
                    fontWeight = FontWeight.Bold,
                    textAlign = TextAlign.Center
                )
                Spacer(Modifier.height(16.dp))
                Surface(
                    color = MaterialTheme.colorScheme.surfaceVariant,
                    shape = MaterialTheme.shapes.medium
                ) {
                    Row(
                        modifier = Modifier.padding(horizontal = 14.dp, vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        Icon(
                            Icons.Outlined.LaptopMac,
                            contentDescription = null,
                            tint = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.size(18.dp)
                        )
                        Text(
                            "Dowse on your Mac › Settings › Phone",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                }
                Spacer(Modifier.weight(1f))
                Button(
                    onClick = { openScanner() },
                    modifier = Modifier.fillMaxWidth().heightIn(min = 50.dp)
                ) {
                    Text("Scan QR Code", fontWeight = FontWeight.SemiBold)
                }
                Spacer(Modifier.height(8.dp))
                OutlinedButton(
                    onClick = { vm.pairingShowManual = true; cameraMessage = null },
                    modifier = Modifier.fillMaxWidth().heightIn(min = 50.dp)
                ) {
                    Text("Enter Code Instead", fontWeight = FontWeight.SemiBold)
                }
                if (cameraMessage != null) {
                    Spacer(Modifier.height(8.dp))
                    Text(
                        cameraMessage!!,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.error,
                        textAlign = TextAlign.Center
                    )
                }
            }
        } else {
            Column(
                modifier = Modifier
                    .padding(padding)
                    .padding(24.dp)
                    .fillMaxSize()
                    .imePadding(),
                verticalArrangement = Arrangement.spacedBy(12.dp)
            ) {
                TextButton(onClick = { vm.pairingShowManual = false; errorText = null }) {
                    Text("Back")
                }
                Text("Connect to your Mac", style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Bold)
                OutlinedTextField(
                    value = address,
                    onValueChange = {
                        address = it
                        vm.pairingAddress = it
                        fetchedFingerprint = null
                        vm.pairingFingerprint = null
                        errorText = null
                    },
                    label = { Text("Mac address") },
                    placeholder = { Text("e.g. 192.168.1.4:7842") },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth()
                )
                if (fetchedFingerprint == null) {
                    Button(
                        onClick = {
                            isWorking = true
                            errorText = null
                            scope.launch {
                                try {
                                    val fp = client.fetchServerFingerprint(address)
                                    fetchedFingerprint = fp
                                    vm.pairingFingerprint = fp
                                } catch (e: Exception) {
                                    errorText = DowseApiClient.friendlyError(e)
                                } finally {
                                    isWorking = false
                                }
                            }
                        },
                        enabled = !isWorking && address.isNotBlank(),
                        modifier = Modifier.fillMaxWidth().heightIn(min = 50.dp)
                    ) {
                        Text(if (isWorking) "Checking…" else "Find My Mac")
                    }
                } else {
                    Text(
                        "Security code: ${DowseApiClient.formatShortFingerprint(fetchedFingerprint!!)}",
                        fontFamily = FontFamily.Monospace,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                    OutlinedTextField(
                        value = code,
                        onValueChange = { code = it; vm.pairingCode = it; errorText = null },
                        label = { Text("6-digit code shown on Mac") },
                        singleLine = true,
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
                        modifier = Modifier.fillMaxWidth()
                    )
                    Button(
                        onClick = {
                            isWorking = true
                            errorText = null
                            scope.launch {
                                try {
                                    val (tok, host) = client.pair(code, fetchedFingerprint)
                                    onPaired(host, tok, client.pinnedFingerprint.orEmpty())
                                } catch (e: Exception) {
                                    errorText = DowseApiClient.friendlyError(e)
                                } finally {
                                    isWorking = false
                                }
                            }
                        },
                        enabled = !isWorking && code.filter(Char::isDigit).length >= 6,
                        modifier = Modifier.fillMaxWidth().heightIn(min = 50.dp)
                    ) {
                        Text(if (isWorking) "Connecting…" else "Connect")
                    }
                }
                if (errorText != null) {
                    Text(
                        errorText!!,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.error
                    )
                }
            }
        }
    }
}
