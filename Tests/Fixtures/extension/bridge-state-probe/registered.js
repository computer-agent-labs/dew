// Registered at run time: it ran, and its message reached the extension's worker.
document.documentElement.dataset.dewRegistered = 'ran';
chrome.runtime.sendMessage({ registered: true }).then(
  (r) => { document.documentElement.dataset.dewRegisteredReply = JSON.stringify(r); },
  (e) => { document.documentElement.dataset.dewRegisteredReply = JSON.stringify({ error: String(e) }); });
