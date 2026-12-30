// chrome.cookies from an extension page, for the engine self-test. Each call answers "ok" or the error.
window.setCookie = (url, name, value) =>
  chrome.cookies.set({ url, name, value, path: '/', expirationDate: Date.now() / 1000 + 3600 })
    .then(c => (c ? 'ok' : String(chrome.runtime.lastError && chrome.runtime.lastError.message)), e => String(e))
window.removeCookie = (url, name) =>
  chrome.cookies.remove({ url, name }).then(() => 'ok', e => String(e))
