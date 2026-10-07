// Content script: marks the page, round-trips a message through the service worker, and relays
// extension state into the page (DOM attributes + window messages) so tests can assert with plain JS.
(function () {
  const root = document.documentElement;
  root.setAttribute('data-dewprobe', 'cs-ran');
  function publish(name, value) {
    try { root.setAttribute('data-dewprobe-' + name, JSON.stringify(value)); } catch (e) {}
    window.postMessage({source: 'dewprobe', name: name, value: value}, '*');
  }
  chrome.runtime.sendMessage({type: 'cs-hello', url: location.href, origin: location.origin}, function (resp) {
    publish('resp', resp || null);
  });
  chrome.runtime.onMessage.addListener(function (msg, sender, sendResponse) {
    if (msg.type === 'ping-cs') sendResponse({pong: location.href});
  });
  chrome.storage.onChanged.addListener(function (changes) {
    if (changes.popupResult) publish('popup', changes.popupResult.newValue);
    if (changes.contextMenuClick) publish('contextmenu', changes.contextMenuClick.newValue);
  });
  // Page → extension requests: window.postMessage({type: 'dewprobe-request', what: 'probe'}, '*')
  window.addEventListener('message', function (e) {
    if (e.source !== window || !e.data || e.data.type !== 'dewprobe-request') return;
    if (e.data.what === 'native') {
      chrome.runtime.sendMessage({type: 'native-request', host: e.data.host}, function (resp) { publish('native', resp || null); });
      return;
    }
    if (e.data.what === 'open-tab') {
      chrome.runtime.sendMessage({type: 'open-tab', url: e.data.url}, function (resp) { publish('opentab', resp || null); });
      return;
    }
    chrome.runtime.sendMessage({type: 'probe-request', what: e.data.what || 'probe'}, function (resp) {
      publish('probe', resp || null);
    });
  });
})();
