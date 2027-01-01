// Asks what to record (chrome.desktopCapture.chooseDesktopMedia), then records it with the stream id it's given.
window.__result = {}
let held = null
let asking = null

const release = () => {
  held?.getTracks().forEach(track => track.stop())
  held = null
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

// `urlPart`: asks for the page whose address has it, which then gets the recording instead of this page.
window.__choose = async (sources, urlPart) => {
  window.__result.pick = null
  const answered = (id, options) => {
    const error = chrome.runtime.lastError
    window.__result.pick = {id: id || '', sound: !!options?.canRequestAudioTrack, error: error ? error.message : ''}
  }
  try {
    const target = urlPart && (await chrome.tabs.query({})).find(tab => (tab.url || '').includes(urlPart))
    asking = target ? chrome.desktopCapture.chooseDesktopMedia(sources, target, answered)
                    : chrome.desktopCapture.chooseDesktopMedia(sources, answered)
  } catch (e) {
    window.__result.pick = {id: '', sound: false, error: e.message}
  }
}
window.__chooseFromWorker = async (sources, urlPart) => {
  window.__result.pick = null
  window.__result.pick = await chrome.runtime.sendMessage({sources, urlPart})
}
window.__cancel = () => chrome.desktopCapture.cancelChooseDesktopMedia(asking)

window.__record = async (id, sound) => {
  release()
  window.__ended = 0
  const source = {mandatory: {chromeMediaSource: 'desktop', ...(id && {chromeMediaSourceId: id})}}
  try {
    held = await navigator.mediaDevices.getUserMedia({video: source, ...(sound && {audio: source})})
    held.getTracks().forEach(track => track.addEventListener('ended', () => window.__ended++))
    window.__result.record = {ok: true, tracks: held.getTracks().map(track => track.kind).sort(), width: await frameWidth(held)}
  } catch (e) {
    window.__result.record = {ok: false, error: e.name}
  }
}
window.__release = release
window.__result.ready = true
