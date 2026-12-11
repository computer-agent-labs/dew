// Shared by the tab page, the popup and the offscreen document: asks for the microphone and says how it went.
async function askMicrophone() {
  try {
    const stream = await navigator.mediaDevices.getUserMedia({audio: true})
    const tracks = stream.getAudioTracks().map(t => t.readyState)
    stream.getTracks().forEach(t => t.stop())
    return {ok: true, tracks}
  } catch (e) {
    return {ok: false, error: e.name, message: e.message}
  }
}

async function microphoneState() {
  try {
    return (await navigator.permissions.query({name: 'microphone'})).state
  } catch (e) {
    return 'error ' + e.name
  }
}

window.__result = {}
window.__ask = async () => (window.__result.ask = await askMicrophone())
window.__state = async () => (window.__result.state = await microphoneState())
// The offscreen document, through the service worker: asks (`__offscreen`), or holds a recorder's live track
// (`__hold`), reads its state ('live', 'ended', or 'none' with none held) and lets it go.
const offscreen = op => chrome.runtime.sendMessage({type: 'offscreen-mic', op})
window.__offscreen = async () => (window.__result.offscreen = await offscreen('ask'))
window.__hold = async () => (window.__result.hold = await offscreen('hold'))
window.__track = async () => (await offscreen('track')).track
window.__release = async () => offscreen('release')
