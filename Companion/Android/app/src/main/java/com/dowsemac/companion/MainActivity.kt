package com.dowsemac.companion

import android.content.Intent
import android.net.Uri
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.QuestionAnswer
import androidx.compose.material.icons.outlined.Search
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.lifecycle.viewmodel.compose.viewModel
import kotlinx.coroutines.launch

class MainActivity : ComponentActivity() {
    private val pendingPairUri = mutableStateOf<Uri?>(null)

    override fun onCreate(savedInstanceState: Bundle?) {
        enableEdgeToEdge()
        super.onCreate(savedInstanceState)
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

@Composable
private fun DowseAppRoot(
    client: DowseApiClient,
    initialHost: String,
    pendingUri: Uri?,
    onClearPendingUri: () -> Unit,
    onPersist: (String, String, String?, String?) -> Unit,
    vm: DowseViewModel = viewModel()
) {
    val scope = rememberCoroutineScope()
    var paired by remember { mutableStateOf(!client.token.isNullOrBlank()) }
    var macHost by remember { mutableStateOf(initialHost) }
    var linkError by remember { mutableStateOf<String?>(null) }

    LaunchedEffect(pendingUri) {
        val uri = pendingUri ?: return@LaunchedEffect
        val secret = uri.getQueryParameter("secret")
        val fp = uri.getQueryParameter("fp")
        val addrs = uri.getQueryParameters("addr")
        onClearPendingUri()
        if (!secret.isNullOrBlank() && !fp.isNullOrBlank() && addrs.isNotEmpty()) {
            scope.launch {
                try {
                    val (tok, host) = client.pairWithSecret(addrs, secret, fp)
                    macHost = host
                    onPersist(client.serverUrl, host, tok, client.pinnedFingerprint)
                    paired = true
                } catch (e: Exception) {
                    linkError = DowseApiClient.friendlyError(e)
                }
            }
        }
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
            onPaired = { host, tok, fp ->
                macHost = host
                onPersist(client.serverUrl, host, tok, fp)
                paired = true
            }
        )
        vm.showSettings -> SettingsScreen(
            macHost = macHost,
            isConnected = vm.isConnected,
            serverUrl = client.serverUrl,
            fingerprint = client.pinnedFingerprint,
            onDisconnect = {
                client.token = null
                client.pinnedFingerprint = null
                onPersist("", "Mac", null, null)
                vm.showSettings = false
                paired = false
            },
            onDone = { vm.showSettings = false }
        )
        else -> Scaffold(
            bottomBar = {
                NavigationBar(containerColor = MaterialTheme.colorScheme.surface) {
                    NavigationBarItem(
                        selected = vm.selectedTab == 0,
                        onClick = { vm.selectedTab = 0 },
                        icon = { Icon(Icons.Outlined.Search, contentDescription = null) },
                        label = { Text("Search") }
                    )
                    NavigationBarItem(
                        selected = vm.selectedTab == 1,
                        onClick = { vm.selectedTab = 1 },
                        icon = { Icon(Icons.Outlined.QuestionAnswer, contentDescription = null) },
                        label = { Text("Ask") }
                    )
                }
            }
        ) { padding ->
            Box(modifier = Modifier.padding(padding).fillMaxSize()) {
                when (vm.selectedTab) {
                    0 -> SearchScreen(client = client, vm = vm, onOpenSettings = { vm.showSettings = true })
                    else -> AskScreen(client = client, vm = vm)
                }
            }
        }
    }
}
