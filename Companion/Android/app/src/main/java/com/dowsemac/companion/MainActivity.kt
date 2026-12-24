package com.dowsemac.companion

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.viewModels
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Home
import androidx.compose.material.icons.outlined.Lock
import androidx.compose.material.icons.outlined.QuestionAnswer
import androidx.compose.material.icons.outlined.Search
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.unit.dp
import androidx.compose.ui.Modifier
import kotlinx.coroutines.launch

class MainActivity : ComponentActivity() {
    private val vm: DowseViewModel by viewModels()

    override fun onStart() {
        super.onStart()
        VaultStore.clearOpened(cacheDir)
    }

    /** Leaving the app locks the Vault. Turning the phone does not. */
    override fun onStop() {
        super.onStop()
        if (!isChangingConfigurations) vm.lockVault()
    }

    private val pendingPairUri = mutableStateOf<Uri?>(null)

    override fun onCreate(savedInstanceState: Bundle?) {
        enableEdgeToEdge()
        super.onCreate(savedInstanceState)
        // Keeps names of private papers out of the picture Android shows in the app switcher.
        if (Build.VERSION.SDK_INT >= 33) setRecentsScreenshotEnabled(false)
        if (intent?.action == Intent.ACTION_VIEW && intent.data?.scheme == "dowse") {
            pendingPairUri.value = intent.data
        }
        val prefs = getSharedPreferences("dowse_meta", MODE_PRIVATE)
        val secure = SecureTokenStore(this)
        val client = DowseApiClient(
            serverUrl = prefs.getString("serverUrl", "").orEmpty(),
            token = secure.load("token"),
            pinnedFingerprint = secure.load("fingerprint")
        )
        val initialHost = prefs.getString("macHost", "Mac") ?: "Mac"

        setContent {
            DowseTheme {
                Surface(modifier = Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
                    DowseAppRoot(
                        vm = vm,
                        client = client,
                        initialHost = initialHost,
                        pendingUri = pendingPairUri.value,
                        onClearPendingUri = { pendingPairUri.value = null },
                        onPersist = { url, host, tok, fp ->
                            prefs.edit().putString("serverUrl", url).putString("macHost", host).apply()
                            if (tok != null) secure.save("token", tok) else secure.delete("token")
                            if (fp != null) secure.save("fingerprint", fp) else secure.delete("fingerprint")
                        }
                    )
                }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        if (intent.action == Intent.ACTION_VIEW && intent.data?.scheme == "dowse") {
            pendingPairUri.value = intent.data
        }
    }
}

private val TABS = listOf(
    "Home" to Icons.Outlined.Home,
    "Search" to Icons.Outlined.Search,
    "Ask" to Icons.Outlined.QuestionAnswer,
    "Vault" to Icons.Outlined.Lock
)

@Composable
private fun DowseAppRoot(
    client: DowseApiClient,
    initialHost: String,
    pendingUri: Uri?,
    onClearPendingUri: () -> Unit,
    onPersist: (String, String, String?, String?) -> Unit,
    vm: DowseViewModel
) {
    val scope = rememberCoroutineScope()
    val context = androidx.compose.ui.platform.LocalContext.current
    val vault = remember { VaultStore(java.io.File(context.filesDir, "vault")) }
    val files = remember { FileActions(context, scope, client, vault) { if (vm.vaultUnlocked) vm.loadVault(vault) } }
    var paired by remember { mutableStateOf(!client.token.isNullOrBlank()) }
    var macHost by remember { mutableStateOf(initialHost) }
    var pendingLink by remember { mutableStateOf<ParsedPairingLink?>(null) }
    var linkError by remember { mutableStateOf<String?>(null) }

    LaunchedEffect(pendingUri) {
        val uri = pendingUri ?: return@LaunchedEffect
        onClearPendingUri()
        val parsed = PairingLinkParser.parse(uri.toString())
        if (parsed != null) {
            pendingLink = parsed
        }
    }

    if (pendingLink != null) {
        val link = pendingLink!!
        val title = if (paired) "Replace $macHost with ${link.macName}?" else "Connect to ${link.macName}?"
        AlertDialog(
            onDismissRequest = { pendingLink = null },
            title = { Text(title) },
            confirmButton = {
                TextButton(onClick = {
                    pendingLink = null
                    scope.launch {
                        try {
                            val (tok, host) = client.pairWithSecret(link.addresses, link.secret, link.fingerprint)
                            macHost = host
                            onPersist(client.serverUrl, host, tok, client.pinnedFingerprint)
                            paired = true
                        } catch (e: Exception) {
                            linkError = DowseApiClient.friendlyError(e)
                        }
                    }
                }) { Text("Connect") }
            },
            dismissButton = {
                TextButton(onClick = { pendingLink = null }) { Text("Cancel") }
            }
        )
    }

    if (linkError != null) {
        AlertDialog(
            onDismissRequest = { linkError = null },
            title = { Text("Couldn't connect") },
            text = { Text(linkError!!) },
            confirmButton = { TextButton(onClick = { linkError = null }) { Text("OK") } }
        )
    }

    when {
        !paired -> PairingScreen(
            client = client,
            vm = vm,
            onPaired = { host, tok, fp ->
                macHost = host
                onPersist(client.serverUrl, host, tok, fp)
                paired = true
            },
            onPairingLink = { pendingLink = it }
        )
        vm.showSettings -> SettingsScreen(
            macHost = macHost,
            isConnected = vm.isConnected,
            serverUrl = client.serverUrl,
            fingerprint = client.pinnedFingerprint,
            onRemoveVault = {
                vault.removeAll()
                if (vm.vaultUnlocked) vm.loadVault(vault)
            },
            onDisconnect = {
                files.cancel()
                client.clearSavedPairing(context.cacheDir)
                onPersist("", "Mac", null, null)
                vm.clearSession(context.cacheDir)
                macHost = "Mac"
                paired = false
            },
            onDone = { vm.showSettings = false }
        )
        else -> Scaffold(
            bottomBar = {
                Column {
                    FileActionBar(files)
                    NavigationBar(containerColor = MaterialTheme.colorScheme.surface, tonalElevation = 0.dp) {
                        TABS.forEachIndexed { index, (label, icon) ->
                            NavigationBarItem(
                                selected = vm.selectedTab == index,
                                onClick = { vm.selectedTab = index },
                                icon = { Icon(icon, contentDescription = null) },
                                label = { Text(label) },
                                colors = NavigationBarItemDefaults.colors(
                                    indicatorColor = MaterialTheme.colorScheme.primaryContainer,
                                    selectedIconColor = MaterialTheme.colorScheme.onPrimaryContainer
                                )
                            )
                        }
                    }
                }
            }
        ) { padding ->
            Box(modifier = Modifier.padding(padding).fillMaxSize()) {
                when (vm.selectedTab) {
                    0 -> HomeScreen(client, vm, files, onSearch = { vm.selectedTab = 1; vm.focusSearch = true }, onOpenSettings = { vm.showSettings = true })
                    1 -> SearchScreen(client, vm, files)
                    2 -> AskScreen(client, vm, files)
                    else -> VaultScreen(client, vm, vault, files)
                }
            }
        }
    }
}
