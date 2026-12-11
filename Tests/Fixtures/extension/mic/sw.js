// The offscreen document asks for the microphone the way a recorder's would: it can't show a prompt, so it gets the
// microphone only once the extension's own page was allowed it.
async function ensureOffscreen() {
  if (await chrome.offscreen.hasDocument()) return
  await chrome.offscreen.createDocument({url: 'offscreen.html', reasons: ['USER_MEDIA'], justification: 'Records the microphone'})
}

chrome.runtime.onMessage.addListener((message, sender, reply) => {
  if (message?.type !== 'offscreen-mic') return false
  ensureOffscreen()
    .then(() => chrome.runtime.sendMessage({type: 'offscreen-mic-op', op: message.op || 'ask'}))
    .then(reply, e => reply({ok: false, error: 'offscreen ' + (e?.message || e)}))
  return true
})
