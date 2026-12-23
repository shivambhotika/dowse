package com.dowsemac.companion

import android.content.Intent
import android.net.Uri
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.core.content.FileProvider
import kotlinx.coroutines.launch
import java.io.File

private val OreFillDark = Color(0xFFE5B84B)
private val OreFillLight = Color(0xFFC99A2E)
private val OreTextLight = Color(0xFF9A5B0B)
private val OnOre = Color(0xFF1A1408)

class MainActivity : ComponentActivity() {
    private val pendingPairUri = mutableStateOf<Uri?>(null)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (intent?.action == Intent.ACTION_VIEW && intent.data?.scheme == "dowse") {
            pendingPairUri.value = intent.data
        }
        val prefs = getSharedPreferences("dowse_meta", MODE_PRIVATE)
        val secure = SecureTokenStore(this)
        val initialUrl = prefs.getString("serverUrl", "").orEmpty()
        val initialHost = prefs.getString("macHost", "Mac") ?: "Mac"
        val client = DowseApiClient(
            serverUrl = initialUrl,
            token = secure.load("token"),
            pinnedFingerprint = secure.load("fingerprint")
        )

        setContent {
            val dark = isSystemInDarkTheme()
            val scheme = if (dark) {
                darkColorScheme(
                    primary = OreFillDark,
                    onPrimary = OnOre,
                    background = Color(0xFF0B0B0D),
                    surface = Color(0xFF18181B)
                )
            } else {
                lightColorScheme(
                    primary = OreFillLight,
                    onPrimary = OnOre,
                    background = Color(0xFFF5F5F7),
                    surface = Color(0xFFFFFFFF)
                )
            }
            val oreText = if (dark) OreFillDark else OreTextLight

            MaterialTheme(colorScheme = scheme) {
                Surface(modifier = Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
                    DowseCompanionRoot(
                        client = client,
                        initialHost = initialHost,
                        oreText = oreText,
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

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun DowseCompanionRoot(
    client: DowseApiClient,
    initialHost: String,
    oreText: Color,
    pendingUri: Uri?,
    onClearPendingUri: () -> Unit,
    onPersist: (String, String, String?, String?) -> Unit
) {
    var paired by remember { mutableStateOf(!client.token.isNullOrBlank()) }
    var macHost by remember { mutableStateOf(initialHost) }
    var selectedTab by remember { mutableStateOf(0) }
    var showSettings by remember { mutableStateOf(false) }

    if (!paired) {
        PairingScreen(
            client = client,
            oreText = oreText,
            onPaired = { host, tok, fp ->
                macHost = host
                onPersist(client.serverUrl, host, tok, fp)
                paired = true
            }
        )
    } else if (showSettings) {
        Scaffold(
            topBar = {
                TopAppBar(
                    title = { Text("Settings") },
                    navigationIcon = {
                        TextButton(onClick = { showSettings = false }) { Text("Done") }
                    }
                )
            }
        ) { padding ->
            Column(
                modifier = Modifier.padding(padding).padding(20.dp).fillMaxSize(),
                verticalArrangement = Arrangement.spacedBy(12.dp)
            ) {
                Text("Connected to $macHost", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold)
                Text(
                    "Your Mac's files stay on your Mac. Connections are encrypted.",
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
                Spacer(Modifier.height(8.dp))
                OutlinedButton(onClick = {
                    client.token = null
                    client.pinnedFingerprint = null
                    onPersist("", "Mac", null, null)
                    showSettings = false
                    paired = false
                }) { Text("Disconnect") }
            }
        }
    } else {
        Scaffold(
            topBar = {
                TopAppBar(
                    title = { Text(if (selectedTab == 0) "Search" else "Ask") },
                    actions = {
                        TextButton(onClick = { showSettings = true }) { Text("Settings") }
                    }
                )
            },
            bottomBar = {
                NavigationBar {
                    NavigationBarItem(
                        selected = selectedTab == 0,
                        onClick = { selectedTab = 0 },
                        icon = { Text("S", fontWeight = FontWeight.Bold) },
                        label = { Text("Search") }
                    )
                    NavigationBarItem(
                        selected = selectedTab == 1,
                        onClick = { selectedTab = 1 },
                        icon = { Text("?", fontWeight = FontWeight.Bold) },
                        label = { Text("Ask") }
                    )
                }
            }
        ) { padding ->
            Box(modifier = Modifier.padding(padding).fillMaxSize()) {
                when (selectedTab) {
                    0 -> SearchScreen(client, oreText)
                    else -> AskScreen(client, oreText)
                }
            }
        }
    }

    if (pendingUri != null) {
        val name = pendingUri.getQueryParameter("name") ?: "Mac"
        val addresses = pendingUri.getQueryParameters("u").filter { it.isNotBlank() }
        val secret = pendingUri.getQueryParameter("s").orEmpty()
        val fp = pendingUri.getQueryParameter("fp").orEmpty()
        val scope = rememberCoroutineScope()
        var isLinking by remember(pendingUri) { mutableStateOf(false) }
        var linkError by remember(pendingUri) { mutableStateOf<String?>(null) }

        AlertDialog(
            onDismissRequest = { if (!isLinking) onClearPendingUri() },
            title = { Text("Connect to $name?") },
            text = {
                Column {
                    Text("Search your Mac's files over an encrypted local connection.")
                    if (linkError != null) {
                        Spacer(Modifier.height(8.dp))
                        Text(linkError!!, color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall)
                    }
                }
            },
            dismissButton = {
                TextButton(enabled = !isLinking, onClick = onClearPendingUri) { Text("Cancel") }
            },
            confirmButton = {
                TextButton(
                    enabled = !isLinking && addresses.isNotEmpty() && secret.isNotBlank() && fp.isNotBlank(),
                    onClick = {
                        scope.launch {
                            isLinking = true
                            linkError = null
                            try {
                                val (tok, host) = client.pairWithSecret(addresses, secret, fp)
                                macHost = host
                                onPersist(client.serverUrl, host, tok, client.pinnedFingerprint)
                                paired = true
                                onClearPendingUri()
                            } catch (e: Exception) {
                                linkError = e.message ?: "Can't reach $name."
                            }
                            isLinking = false
                        }
                    }
                ) { Text(if (isLinking) "Connecting…" else "Connect") }
            }
        )
    }
}

@Composable
fun PairingScreen(
    client: DowseApiClient,
    oreText: Color,
    onPaired: (String, String, String?) -> Unit
) {
    var address by remember { mutableStateOf(client.serverUrl) }
    var code by remember { mutableStateOf("") }
    var probedFp by remember { mutableStateOf<String?>(null) }
    var isWorking by remember { mutableStateOf(false) }
    var errorText by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()

    Column(
        modifier = Modifier.fillMaxSize().padding(24.dp),
        verticalArrangement = Arrangement.Center
    ) {
        Text("Find anything on your Mac, from your phone.", style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Bold)
        Spacer(Modifier.height(6.dp))
        Text(
            "Dowse on your Mac › Settings › Phone",
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant
        )
        Spacer(Modifier.height(20.dp))

        if (probedFp != null) {
            Text("Does this match your Mac?", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
            Spacer(Modifier.height(8.dp))
            Text(
                DowseApiClient.formatShortFingerprint(probedFp!!),
                fontFamily = FontFamily.Monospace,
                style = MaterialTheme.typography.titleLarge,
                color = oreText
            )
            Spacer(Modifier.height(16.dp))
            Button(
                onClick = {
                    scope.launch {
                        isWorking = true
                        errorText = null
                        try {
                            val (tok, host) = client.pair(code, probedFp)
                            onPaired(host, tok, client.pinnedFingerprint)
                        } catch (e: Exception) {
                            errorText = e.message ?: "Couldn't pair."
                            probedFp = null
                        }
                        isWorking = false
                    }
                },
                enabled = !isWorking,
                modifier = Modifier.fillMaxWidth().height(48.dp)
            ) { Text(if (isWorking) "Connecting…" else "Yes, It Matches") }
            TextButton(onClick = { probedFp = null }, modifier = Modifier.fillMaxWidth()) { Text("Cancel") }
        } else {
            OutlinedTextField(
                value = address,
                onValueChange = { address = it },
                label = { Text("Mac address (e.g. 192.168.1.10:7842)") },
                singleLine = true,
                modifier = Modifier.fillMaxWidth()
            )
            Spacer(Modifier.height(12.dp))
            OutlinedTextField(
                value = code,
                onValueChange = { code = it },
                label = { Text("6-digit code") },
                singleLine = true,
                modifier = Modifier.fillMaxWidth()
            )
            if (errorText != null) {
                Spacer(Modifier.height(8.dp))
                Text(errorText!!, color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall)
            }
            Spacer(Modifier.height(16.dp))
            Button(
                onClick = {
                    scope.launch {
                        isWorking = true
                        errorText = null
                        try {
                            probedFp = client.fetchServerFingerprint(address)
                        } catch (e: Exception) {
                            errorText = e.message ?: "Can't reach your Mac."
                        }
                        isWorking = false
                    }
                },
                enabled = !isWorking && address.isNotBlank() && code.filter(Char::isDigit).length >= 6,
                modifier = Modifier.fillMaxWidth().height(48.dp)
            ) { Text(if (isWorking) "Checking Mac…" else "Continue") }
        }
    }
}

@Composable
fun SearchScreen(client: DowseApiClient, oreText: Color) {
    var query by remember { mutableStateOf("") }
    var kind by remember { mutableStateOf("all") }
    var hits by remember { mutableStateOf<List<SearchHit>>(emptyList()) }
    var status by remember { mutableStateOf<String?>(null) }
    var downloadingId by remember { mutableStateOf<String?>(null) }
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val kinds = listOf("all" to "All", "pdf" to "PDFs", "doc" to "Docs", "img" to "Images", "code" to "Code")

    LaunchedEffect(query, kind) {
        val q = query.trim()
        if (q.isEmpty()) {
            hits = emptyList()
            status = null
            return@LaunchedEffect
        }
        kotlinx.coroutines.delay(160)
        try {
            val (results, _) = client.search(q, kind)
            hits = results
            status = if (results.isEmpty()) "No matches for “$q”." else null
        } catch (e: Exception) {
            status = e.message ?: "Can't reach your Mac."
        }
    }

    Column(modifier = Modifier.fillMaxSize().padding(16.dp)) {
        OutlinedTextField(
            value = query,
            onValueChange = { query = it },
            placeholder = { Text("Search your Mac…") },
            singleLine = true,
            modifier = Modifier.fillMaxWidth()
        )
        Spacer(Modifier.height(8.dp))
        Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            kinds.forEach { (id, label) ->
                FilterChip(selected = kind == id, onClick = { kind = id }, label = { Text(label) })
            }
        }
        if (status != null) {
            Spacer(Modifier.height(6.dp))
            Text(status!!, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        Spacer(Modifier.height(8.dp))
        LazyColumn(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            items(hits, key = { it.fileID }) { hit ->
                Card(modifier = Modifier.fillMaxWidth()) {
                    Column(modifier = Modifier.padding(12.dp)) {
                        Text(hit.fileName, fontWeight = FontWeight.SemiBold)
                        val meta = listOfNotNull(
                            hit.pageNumber?.let { "Page $it" },
                            if (hit.isICloudOffloaded) "In iCloud" else null,
                            hit.categoryLabel
                        ).joinToString(" · ")
                        if (meta.isNotBlank()) {
                            Spacer(Modifier.height(2.dp))
                            Text(meta, color = oreText, style = MaterialTheme.typography.labelSmall)
                        }
                        if (hit.snippet.isNotBlank()) {
                            Spacer(Modifier.height(4.dp))
                            Text(hit.snippet, style = MaterialTheme.typography.bodySmall, maxLines = 2)
                        }
                        Spacer(Modifier.height(6.dp))
                        TextButton(
                            enabled = downloadingId == null,
                            onClick = {
                                scope.launch {
                                    downloadingId = hit.fileID
                                    try {
                                        val dir = File(context.cacheDir, "downloads")
                                        val file = client.downloadFile(hit.fileID, hit.fileName, dir)
                                        val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", file)
                                        val intent = Intent(Intent.ACTION_VIEW).apply {
                                            setDataAndType(uri, context.contentResolver.getType(uri) ?: "*/*")
                                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                        }
                                        context.startActivity(Intent.createChooser(intent, hit.fileName))
                                    } catch (e: Exception) {
                                        status = e.message ?: "Couldn't open file."
                                    }
                                    downloadingId = null
                                }
                            }
                        ) {
                            Text(if (downloadingId == hit.fileID) "Downloading…" else "Open")
                        }
                    }
                }
            }
        }
    }
}

@Composable
fun AskScreen(client: DowseApiClient, oreText: Color) {
    var question by remember { mutableStateOf("") }
    var answer by remember { mutableStateOf<AskAnswer?>(null) }
    var isAsking by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()

    Column(modifier = Modifier.fillMaxSize().padding(16.dp)) {
        answer?.let { ans ->
            Card(modifier = Modifier.fillMaxWidth().weight(1f, fill = false)) {
                Column(modifier = Modifier.padding(16.dp)) {
                    Text(ans.text, style = MaterialTheme.typography.bodyLarge)
                    if (ans.sources.isNotEmpty()) {
                        Spacer(Modifier.height(10.dp))
                        ans.sources.forEach { src ->
                            Text(src, color = oreText, style = MaterialTheme.typography.bodySmall)
                        }
                    }
                }
            }
        }
        Spacer(Modifier.weight(1f))
        Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            OutlinedTextField(
                value = question,
                onValueChange = { question = it },
                placeholder = { Text("Ask about your files…") },
                modifier = Modifier.weight(1f)
            )
            Button(
                enabled = !isAsking && question.isNotBlank(),
                onClick = {
                    scope.launch {
                        isAsking = true
                        answer = try {
                            client.ask(question)
                        } catch (e: Exception) {
                            AskAnswer("error", e.message ?: "Can't reach your Mac.", emptyList(), 0)
                        }
                        isAsking = false
                    }
                },
                modifier = Modifier.height(56.dp)
            ) { Text(if (isAsking) "…" else "Ask") }
        }
    }
}
