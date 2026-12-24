package com.dowsemac.companion

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

data class AskTurn(val question: String, val answer: AskAnswer)

class DowseViewModel : ViewModel() {
    var selectedTab by mutableStateOf(0)
    var focusSearch by mutableStateOf(false)
    var showSettings by mutableStateOf(false)

    var query by mutableStateOf("")
    var selectedKind by mutableStateOf("all")
    var results by mutableStateOf<List<SearchHit>>(emptyList())
    var recentFiles by mutableStateOf<List<SearchHit>>(emptyList())
    var homeRecent by mutableStateOf<List<SearchHit>>(emptyList())
    var homeLoaded by mutableStateOf(false)
    var homeError by mutableStateOf<String?>(null)
    var collections by mutableStateOf<List<RemoteCollection>>(emptyList())
    var openCollection by mutableStateOf<RemoteCollection?>(null)
    var collectionItems by mutableStateOf<List<SearchHit>?>(null)
    var collectionError by mutableStateOf<String?>(null)

    var vaultUnlocked by mutableStateOf(false)
    var vaultItems by mutableStateOf<List<VaultItem>>(emptyList())
    var vaultError by mutableStateOf<String?>(null)

    var comingUp by mutableStateOf<List<ComingUpItem>>(emptyList())
    var isSearching by mutableStateOf(false)
    var searchError by mutableStateOf<String?>(null)
    var isConnected by mutableStateOf(false)

    var askInput by mutableStateOf("")
    var isAsking by mutableStateOf(false)
    var askError by mutableStateOf<String?>(null)
    var askHistory by mutableStateOf<List<AskTurn>>(emptyList())

    // Typed pairing state kept across rotation (Bug 18).
    var pairingShowManual by mutableStateOf(false)
    var pairingAddress by mutableStateOf("")
    var pairingCode by mutableStateOf("")
    var pairingFingerprint by mutableStateOf<String?>(null)

    private var searchJob: Job? = null

    fun clearSession(cacheDir: java.io.File) {
        searchJob?.cancel()
        selectedTab = 0
        showSettings = false
        query = ""
        selectedKind = "all"
        results = emptyList()
        recentFiles = emptyList()
        comingUp = emptyList()
        homeRecent = emptyList()
        homeLoaded = false
        homeError = null
        collections = emptyList()
        openCollection = null
        lockVault()
        searchError = null
        isSearching = false
        isConnected = false
        askInput = ""
        askError = null
        askHistory = emptyList()
        pairingShowManual = false
        pairingAddress = ""
        pairingCode = ""
        pairingFingerprint = null
        runCatching { java.io.File(cacheDir, "shared_files").deleteRecursively() }
    }

    fun loadHome(client: DowseApiClient) {
        homeError = null
        viewModelScope.launch {
            try {
                homeRecent = client.recent("all")
                comingUp = client.comingUp()
                collections = runCatching { client.collections() }.getOrDefault(emptyList())
                isConnected = true
            } catch (e: Exception) {
                isConnected = false
                homeError = DowseApiClient.friendlyError(e)
            }
            homeLoaded = true
        }
    }

    fun openCollection(collection: RemoteCollection, client: DowseApiClient) {
        openCollection = collection
        collectionItems = null
        collectionError = null
        viewModelScope.launch {
            try {
                val items = client.collectionItems(collection.id)
                if (openCollection == collection) collectionItems = items
            } catch (e: Exception) {
                if (openCollection == collection) collectionError = DowseApiClient.friendlyError(e)
            }
        }
    }

    fun lockVault() {
        vaultUnlocked = false
        vaultItems = emptyList()
        vaultError = null
    }

    fun loadVault(vault: VaultStore) = changeVault(vault) {}

    fun removeFromVault(item: VaultItem, vault: VaultStore) = changeVault(vault) { vault.remove(item) }

    private fun changeVault(vault: VaultStore, change: () -> Unit) {
        viewModelScope.launch {
            val result = withContext(Dispatchers.IO) { runCatching { change(); vault.list() } }
            if (!vaultUnlocked) return@launch
            result.onSuccess { vaultItems = it; vaultError = null }
                .onFailure { vaultError = "The Vault couldn’t be read on this phone." }
        }
    }

    fun loadIdle(client: DowseApiClient) {
        isSearching = true
        searchError = null
        viewModelScope.launch {
            try {
                recentFiles = client.recent(selectedKind)
                isConnected = true
            } catch (e: Exception) {
                isConnected = false
                searchError = DowseApiClient.friendlyError(e)
            } finally {
                isSearching = false
            }
        }
    }

    fun onQueryChange(newQuery: String, client: DowseApiClient) {
        query = newQuery
        searchJob?.cancel()
        if (newQuery.isBlank()) {
            results = emptyList()
            loadIdle(client)
            return
        }
        searchJob = viewModelScope.launch {
            delay(200)
            runSearch(client)
        }
    }

    fun selectKind(kind: String, client: DowseApiClient) {
        selectedKind = kind
        if (query.isBlank()) loadIdle(client) else runSearch(client)
    }

    fun runSearch(client: DowseApiClient) {
        val q = query.trim()
        if (q.isEmpty()) {
            loadIdle(client)
            return
        }
        isSearching = true
        searchError = null
        viewModelScope.launch {
            try {
                val (hits, _) = client.search(q, selectedKind)
                results = hits
                isConnected = true
            } catch (e: Exception) {
                isConnected = false
                searchError = DowseApiClient.friendlyError(e)
            } finally {
                isSearching = false
            }
        }
    }

    fun submitAsk(client: DowseApiClient, prompt: String? = null) {
        val q = (prompt ?: askInput).trim()
        if (q.isEmpty() || isAsking) return
        askInput = q
        isAsking = true
        askError = null
        viewModelScope.launch {
            try {
                val ans = client.ask(q)
                askHistory = askHistory + AskTurn(q, ans)
                askInput = ""
                isConnected = true
            } catch (e: Exception) {
                // Keep the user's question so they can retry.
                askError = DowseApiClient.friendlyError(e)
                isConnected = false
            } finally {
                isAsking = false
            }
        }
    }

    fun clearAskHistory() {
        askHistory = emptyList()
        askError = null
    }
}
