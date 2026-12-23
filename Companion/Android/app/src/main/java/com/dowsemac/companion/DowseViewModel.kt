package com.dowsemac.companion

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

data class AskTurn(val question: String, val answer: AskAnswer)

class DowseViewModel : ViewModel() {
    var selectedTab by mutableStateOf(0)
    var showSettings by mutableStateOf(false)

    var query by mutableStateOf("")
    var selectedKind by mutableStateOf("all")
    var results by mutableStateOf<List<SearchHit>>(emptyList())
    var recentFiles by mutableStateOf<List<SearchHit>>(emptyList())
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

    fun loadIdle(client: DowseApiClient) {
        isSearching = true
        searchError = null
        viewModelScope.launch {
            try {
                recentFiles = client.recent(selectedKind)
                comingUp = client.comingUp()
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
