// Answers the content script's ping after a chrome.storage round trip.
chrome.runtime.onMessage.addListener((message, sender, sendResponse) => {
  if (!message || !message.ping) return;
  chrome.storage.local.set({ pinged: 'yes' })
    .then(() => chrome.storage.local.get('pinged'))
    .then((stored) => sendResponse({ pong: 'pong:' + chrome.runtime.id.length + ':' + (stored.pinged || 'nostore') + ':'
                                           + (/ Chrome\//.test(navigator.userAgent) ? 'chrome' : 'other') }),
          (error) => sendResponse({ pong: 'storage error: ' + error }));
  return true;
});
