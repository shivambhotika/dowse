chrome.runtime.onInstalled.addListener(() => {
  chrome.contextMenus.create({
    id: 'dowse-save',
    title: 'Save to Dowse',
    contexts: ['page', 'selection', 'link']
  });
});

async function saveCapture(payload) {
  const { dowseToken } = await chrome.storage.local.get('dowseToken');
  if (!dowseToken) return { ok: false, reason: 'pair' };
  try {
    const r = await fetch('https://127.0.0.1:7842/api/capture', {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        'Authorization': `Bearer ${dowseToken}`
      },
      body: JSON.stringify(payload)
    });
    if (r.status === 401) {
      await chrome.storage.local.remove('dowseToken');
      return { ok: false, reason: 'pair' };
    }
    if (!r.ok) return { ok: false, reason: 'error' };
    return { ok: true, data: await r.json() };
  } catch {
    return { ok: false, reason: 'offline' };
  }
}

chrome.contextMenus.onClicked.addListener(async (info, tab) => {
  if (info.menuItemId !== 'dowse-save') return;
  await saveCapture({
    title: tab?.title || 'Web Clip',
    url: info.linkUrl || info.pageUrl || tab?.url || '',
    text: info.selectionText || ''
  });
});

chrome.commands.onCommand.addListener(async (command) => {
  if (command !== 'save-to-dowse') return;
  const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
  if (!tab) return;
  let selection = '';
  try {
    const [{ result }] = await chrome.scripting.executeScript({
      target: { tabId: tab.id },
      func: () => window.getSelection()?.toString() || ''
    });
    selection = result || '';
  } catch {}
  await saveCapture({
    title: tab.title || 'Web Clip',
    url: tab.url || '',
    text: selection
  });
});
