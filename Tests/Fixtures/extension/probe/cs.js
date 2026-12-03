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
  chrome.storage.local.get('firstRun', function (s) { publish('firstrun', s.firstRun || null); });
  chrome.runtime.onMessage.addListener(function (msg, sender, sendResponse) {
    if (msg.type === 'ping-cs') sendResponse({pong: location.href});
    if (msg.type === 'menu-append') sendResponse(appendMenu());
  });

  // An inline menu like Bitwarden's on /extension/login.html: focusing a field asks the service worker, which adds an
  // extension iframe in a closed shadow root; the frame's position (from the service worker, over a port) is applied
  // only while document.hasFocus(), as Bitwarden's updateIframePosition does.
  const menuPage = /\/extension\/login\.html$/.test(location.pathname);
  let menuFrame = null;
  function appendMenu() {
    if (menuFrame && menuFrame.isConnected) return 'present';  // a test may take it out (a new frame, a new port)
    const host = document.createElement('dewprobe-menu');
    const shadow = host.attachShadow({mode: 'closed'});
    menuFrame = document.createElement('iframe');
    menuFrame.src = chrome.runtime.getURL('menu.html');
    menuFrame.style.cssText = 'position: fixed; border: 0; top: 0; left: 0; width: 0; height: 0; z-index: 2147483647;';
    shadow.appendChild(menuFrame);
    document.documentElement.appendChild(host);
    return 'appended';
  }
  if (menuPage) {
    document.addEventListener('focusin', function (e) {
      if (!e.target || e.target.tagName !== 'INPUT') return;
      publish('menufocus', {field: e.target.id, hasFocus: document.hasFocus(), vis: document.visibilityState});
      chrome.runtime.sendMessage({type: 'menu-open'}, function (resp) { publish('menuopen', resp || null); });
    }, true);
    window.addEventListener('message', function (e) {
      if (!menuFrame || e.source !== menuFrame.contentWindow || !e.data || !e.data.dewprobeMenu) return;
      const m = e.data.dewprobeMenu;
      const hasFocus = document.hasFocus();
      if (hasFocus) Object.assign(menuFrame.style, m.position);
      const r = menuFrame.getBoundingClientRect();
      publish('menu', {portTabId: m.tabId, hasFocus: hasFocus, vis: document.visibilityState, width: Math.round(r.width), height: Math.round(r.height)});
    });
  }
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
    if (e.data.what === 'busy') {
      // The service worker kept at work (quit-stress): storage writes and a fetch that never answers, until the quit.
      chrome.runtime.sendMessage({type: 'busy', ms: e.data.ms}, function (resp) { publish('busy', resp || null); });
      return;
    }
    if (e.data.what === 'discard-tab') {
      chrome.runtime.sendMessage({type: 'discard-tab'}, function (resp) { publish('discard', resp || null); });
      return;
    }
    if (e.data.what === 'open-tab') {
      chrome.runtime.sendMessage({type: 'open-tab', url: e.data.url}, function (resp) { publish('opentab', resp || null); });
      return;
    }
    if (e.data.what === 'update-tab') {
      chrome.runtime.sendMessage({type: 'update-tab', tabId: e.data.tabId, url: e.data.url}, function (resp) { publish('updatetab', resp || null); });
      return;
    }
    if (e.data.what === 'tab-url') {
      chrome.runtime.sendMessage({type: 'tab-url', tabId: e.data.tabId}, function (resp) { publish('taburl', resp || null); });
      return;
    }
    if (e.data.what === 'popup-open-tab') {
      // The next popup opens a tab at e.data.url (popup.js), as a password manager's "Launch site" does.
      chrome.storage.local.set({popupOpenTab: e.data.url}, function () { publish('popupopentab', true); });
      return;
    }
    if (e.data.what === 'tab-op') {
      chrome.runtime.sendMessage({type: 'tab-op', op: e.data.op, url: e.data.url}, function (resp) { publish('tab-op', resp || null); });
      return;
    }
    if (e.data.what === 'set-popup' || e.data.what === 'open-popup' || e.data.what === 'window-types') {
      chrome.runtime.sendMessage({type: e.data.what, popup: e.data.popup}, function (resp) { publish(e.data.what, resp || null); });
      return;
    }
    if (e.data.what === 'action') {
      // chrome.action setIcon / setBadgeText / setBadgeBackgroundColor / setBadgeTextColor, for this tab or globally.
      try {
        chrome.runtime.sendMessage({type: 'set-action', scope: e.data.scope, icon: e.data.icon, badge: e.data.badge,
                                    color: e.data.color, textColor: e.data.textColor},
                                   function (resp) {
                                     const err = chrome.runtime.lastError;
                                     publish('action', resp || {error: err ? err.message : 'no response'});
                                   });
      } catch (err) {
        publish('action', {error: 'sendMessage threw: ' + err.message});  // e.g. the extension reloaded under this page
      }
      return;
    }
    if (e.data.what === 'bw-unlock' || e.data.what === 'bw-popouts') {
      chrome.runtime.sendMessage({type: e.data.what}, function (resp) {
        const err = chrome.runtime.lastError;
        publish(e.data.what, resp || {error: err ? err.message : 'no response'});
      });
      return;
    }
    if (e.data.what === 'open-window' || e.data.what === 'close-window' || e.data.what === 'resize-window' ||
        e.data.what === 'window-bounds') {
      chrome.runtime.sendMessage({type: e.data.what, url: e.data.url, width: e.data.width, height: e.data.height},
                                 function (resp) { publish(e.data.what, resp || null); });
      return;
    }
    chrome.runtime.sendMessage({type: 'probe-request', what: e.data.what || 'probe'}, function (resp) {
      publish('probe', resp || null);
    });
  });
})();
