// Asks what to record from the service worker, which has no page of its own (recorder.js's `__chooseFromWorker`).
chrome.runtime.onMessage.addListener((message, sender, answer) => {
  const answered = (id, options) => {
    const error = chrome.runtime.lastError
    answer({id: id || '', sound: !!options?.canRequestAudioTrack, error: error ? error.message : ''})
  }
  chrome.tabs.query({}).then(tabs => {
    const target = message.urlPart && tabs.find(tab => (tab.url || '').includes(message.urlPart))
    if (target) chrome.desktopCapture.chooseDesktopMedia(message.sources, target, answered)
    else chrome.desktopCapture.chooseDesktopMedia(message.sources, answered)
  })
  return true
})
