// The inline menu's extension frame: like Bitwarden's menu-list iframe, it connects a port to the service worker and
// relays what it is told (its position) to the page's content script.
const port = chrome.runtime.connect({name: 'dewprobe-menu'});
port.onMessage.addListener(function (m) { parent.postMessage({dewprobeMenu: m}, '*'); });
