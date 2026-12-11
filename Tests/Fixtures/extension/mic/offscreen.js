// Asked by the service worker: asks for the microphone and says how it went, or holds a live track the way a recorder
// does, reads its state and lets it go.
let held = null
const heldTrack = () => (held ? held.getAudioTracks()[0].readyState : 'none')
const release = () => {
  held?.getTracks().forEach(t => t.stop())
  held = null
}
const ops = {
  ask: () => Promise.all([askMicrophone(), microphoneState()]).then(([ask, state]) => ({...ask, state})),
  hold: async () => {
    release()
    try {
      held = await navigator.mediaDevices.getUserMedia({audio: true})
      return {ok: true, track: heldTrack()}
    } catch (e) {
      return {ok: false, error: e.name}
    }
  },
  track: async () => ({track: heldTrack()}),
  release: async () => {
    release()
    return {ok: true}
  },
}

chrome.runtime.onMessage.addListener((message, sender, reply) => {
  if (message?.type !== 'offscreen-mic-op') return false
  const run = ops[message.op] || ops.ask
  run().then(reply)
  return true
})
