// Captures the page the popup was opened on, both ways an extension can, and says what came of it.
window.__result = {}
let held = null

const activeTab = async () => (await chrome.tabs.query({active: true, lastFocusedWindow: true}))[0]

// chrome.tabCapture.capture: the stream itself.
const capture = options => new Promise((resolve, reject) => {
  chrome.tabCapture.capture(options, stream => {
    const error = chrome.runtime.lastError
    stream ? resolve(stream) : reject(new Error(error ? error.message : 'no stream'))
  })
})

// chrome.tabCapture.getMediaStreamId, then getUserMedia with the id.
const streamID = async () => chrome.tabCapture.getMediaStreamId({targetTabId: (await activeTab()).id})
async function fromStreamID({video, audio}, id) {
  id = id || await streamID()
  const source = {mandatory: {chromeMediaSource: 'tab', chromeMediaSourceId: id}}
  return navigator.mediaDevices.getUserMedia({...(video && {video: source}), ...(audio && {audio: source})})
}

// The width of the stream's first frame, 0 with none in 5 s.
async function frameWidth(stream) {
  const view = document.createElement('video')
  view.muted = true
  view.srcObject = stream
  await Promise.race([
    view.play().then(() => new Promise(done => view.requestVideoFrameCallback(done))),
    new Promise(done => setTimeout(done, 5000)),
  ])
  return view.videoWidth
}

const release = () => {
  held?.getTracks().forEach(track => track.stop())
  held = null
}

// `how`: 'capture' or 'streamID'. Keeps the stream until `__release`.
window.__capture = async (key, how, options) => {
  release()
  try {
    held = await (how === 'capture' ? capture(options) : fromStreamID(options))
    window.__result[key] = {
      ok: true,
      tracks: held.getTracks().map(track => `${track.kind}:${track.readyState}`).sort(),
      width: options.video ? await frameWidth(held) : 0,
    }
  } catch (e) {
    window.__result[key] = {ok: false, error: `${e.name}: ${e.message}`}
  }
}
window.__release = release

// A recorder's page of its own, which outlives the popup: the popup gets the id, this page captures with it.
window.__streamID = async () => { window.__result.streamID = await streamID() }
window.__record = async id => {
  release()
  window.__ended = 0
  try {
    held = await fromStreamID({video: true, audio: true}, id)
    held.getTracks().forEach(track => track.addEventListener('ended', () => window.__ended++))
    window.__result.record = 'recording'
  } catch (e) {
    window.__result.record = `${e.name}: ${e.message}`
  }
}
chrome.tabCapture.onStatusChanged.addListener(info => { window.__status = info.status })

// A stream id for the page itself to use (`consumerTabId`), without using it here.
window.__pageStreamID = async () => {
  const tab = await activeTab()
  window.__result.pageStreamID = await chrome.tabCapture.getMediaStreamId({targetTabId: tab.id, consumerTabId: tab.id})
}
window.__result.ready = true
