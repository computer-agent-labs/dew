// Its button asks for Chrome's own Google sign-in, then does what the spec set in storage (`then`):
// nothing; "web": a web sign-in at once; "late": one some seconds on. `calls` counts the answers.
const ask = (interactive) => new Promise((done) => {
  chrome.identity.getAuthToken({interactive}, () => {
    const error = chrome.runtime.lastError ? chrome.runtime.lastError.message : ''
    chrome.storage.local.get({calls: []}, ({calls}) => chrome.storage.local.set({calls: [...calls, error]}, () => done(error)))
  })
})
const webSignIn = (url) => chrome.identity.launchWebAuthFlow({url, interactive: true}, () => void chrome.runtime.lastError)

chrome.action.onClicked.addListener(async () => {
  // Asked first, as the click ends at the first wait: with no click, Chromium refuses it otherwise on an idle Mac.
  await ask(true)
  const {then, url, wait} = await chrome.storage.local.get({then: '', url: '', wait: 0})
  if (then === 'web') webSignIn(url)
  if (then === 'late') setTimeout(() => webSignIn(url), wait)
})
chrome.runtime.onMessage.addListener((message, _, answer) => {
  ask(message === 'prompt').then(answer)
  return true
})
