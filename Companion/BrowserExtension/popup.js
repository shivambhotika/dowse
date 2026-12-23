(async () => {
  const pairBox = document.getElementById('pairBox');
  const captureBox = document.getElementById('captureBox');
  const msg = document.getElementById('msg');

  function showPair(statusText) {
    pairBox.classList.remove('hidden');
    captureBox.classList.add('hidden');
    msg.textContent = statusText || 'Pair with your Mac to save pages.';
  }

  function showCapture(statusText) {
    pairBox.classList.add('hidden');
    captureBox.classList.remove('hidden');
    msg.textContent = statusText || 'Local HTTPS · 127.0.0.1:7842';
  }

  const { dowseToken } = await chrome.storage.local.get('dowseToken');
  if (!dowseToken) {
    showPair('Pair again');
  } else {
    showCapture();
  }

  let tab = null;
  try {
    [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
    if (tab?.title) document.getElementById('title').value = tab.title;
    if (tab?.id && tab.url && /^https?:/i.test(tab.url)) {
      const [{ result }] = await chrome.scripting.executeScript({
        target: { tabId: tab.id },
        func: () => window.getSelection()?.toString() || ''
      });
      if (result) document.getElementById('note').value = result;
    }
  } catch {
    // Restricted browser pages (chrome://, about:, settings) are expected — fail quietly.
  }

  document.getElementById('pairBtn').addEventListener('click', async () => {
    const code = document.getElementById('code').value.replace(/\D/g, '');
    if (code.length !== 6) { msg.textContent = 'Enter all 6 digits.'; return; }
    msg.textContent = 'Pairing…';
    try {
      const r = await fetch('https://127.0.0.1:7842/api/pair', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ code, deviceName: 'Browser Extension', deviceType: 'browser' })
      });
      const j = await r.json();
      if (!r.ok || !j.token) {
        msg.textContent = j.message || 'Wrong code. Try again.';
        return;
      }
      await chrome.storage.local.set({ dowseToken: j.token });
      showCapture('Paired with your Mac.');
    } catch {
      msg.textContent = "Dowse isn't running";
    }
  });

  document.getElementById('unpair').addEventListener('click', async () => {
    await chrome.storage.local.remove('dowseToken');
    showPair('Disconnected. Pair again to save.');
  });

  document.getElementById('save').addEventListener('click', async () => {
    const { dowseToken: token } = await chrome.storage.local.get('dowseToken');
    if (!token) { showPair('Pair again'); return; }
    msg.textContent = 'Saving…';
    try {
      const r = await fetch('https://127.0.0.1:7842/api/capture', {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
          'Authorization': `Bearer ${token}`
        },
        body: JSON.stringify({
          title: document.getElementById('title').value || tab?.title || 'Web Clip',
          url: tab?.url || '',
          text: document.getElementById('note').value || ''
        })
      });
      if (r.status === 401) {
        await chrome.storage.local.remove('dowseToken');
        showPair('Pair again');
        return;
      }
      const j = await r.json();
      msg.textContent = r.ok ? 'Saved' : (j.error || 'Could not save');
    } catch {
      msg.textContent = "Dowse isn't running";
    }
  });
})();
