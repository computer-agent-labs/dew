// WebRTC loopback between two RTCPeerConnections in the same page (no signalling server needed).
// Usage: const lb = await RTCLoopback.start(stream, {remoteVideo, report}); ... lb.stats()
window.RTCLoopback = {
  // Both peers are in this page, so they only ever need 127.0.0.1. Chromium's host candidate is the Mac's LAN address
  // (or an mDNS name for it), and checks sent there make macOS ask "Allow Dew to find devices on the local network?".
  // Only IPv4 UDP host candidates are signalled, at 127.0.0.1 and the same port: a socket bound to the any-address
  // (a page without camera/mic permission) takes them there, and test launches add a loopback network for a page with
  // it (`--allow-loopback-in-peer-connection`, mDNS names off: EngineWiring). A LAN-bound socket's candidate rewritten
  // this way points at nothing, and its checks stay on 127.0.0.1.
  loopbackCandidate: function (c) {
    if (!c || !c.candidate) return null;
    const f = c.candidate.split(' ');  // candidate:foundation component protocol priority address port typ type ...
    if (f.length < 8 || f[2].toLowerCase() !== 'udp' || f[7] !== 'host' || f[4].indexOf(':') >= 0) return null;
    f[4] = '127.0.0.1';
    return {candidate: f.join(' '), sdpMid: c.sdpMid, sdpMLineIndex: c.sdpMLineIndex, usernameFragment: c.usernameFragment};
  },
  start: async function (stream, opts) {
    opts = opts || {};
    const report = opts.report || function () {};
    const pc1 = new RTCPeerConnection({iceServers: []});
    const pc2 = new RTCPeerConnection({iceServers: []});
    // Local ICE gathering can beat the other peer's asynchronous remote-description setup.
    // Keep those candidates rather than dropping them on InvalidStateError.
    const pending1 = [], pending2 = [];
    const signalled = [];
    function relay(peer, pending, candidate, key) {
      candidate = RTCLoopback.loopbackCandidate(candidate);
      if (!candidate) return;
      signalled.push(candidate.candidate.split(' ').slice(4, 6).join(':'));
      if (!peer.remoteDescription) { pending.push(candidate); return; }
      peer.addIceCandidate(candidate).catch(function (err) { report(key, F.errorString(err)); });
    }
    pc1.onicecandidate = function (e) { relay(pc2, pending2, e.candidate, 'iceError2'); };
    pc2.onicecandidate = function (e) { relay(pc1, pending1, e.candidate, 'iceError1'); };
    pc1.oniceconnectionstatechange = function () { report('ice1', pc1.iceConnectionState); };
    pc2.oniceconnectionstatechange = function () { report('ice2', pc2.iceConnectionState); };
    pc2.onconnectionstatechange = function () { report('connectionState', pc2.connectionState); };
    const remote = new MediaStream();
    pc2.ontrack = function (e) {
      remote.addTrack(e.track);
      report('remoteTracks', remote.getTracks().map(function (t) { return t.kind; }));
      if (opts.remoteVideo && e.track.kind === 'video') { opts.remoteVideo.srcObject = remote; opts.remoteVideo.play().catch(function () {}); }
    };
    const dc = pc1.createDataChannel('e2e');
    pc2.ondatachannel = function (e) { e.channel.onmessage = function (m) { e.channel.send('echo:' + m.data); }; };
    const echoed = new Promise(function (resolve) {
      dc.onmessage = function (m) { resolve(m.data); };
      dc.onopen = function () { dc.send('ping'); };
    });
    echoed.then(function (d) { report('dataChannelEcho', d); });
    stream.getTracks().forEach(function (t) { pc1.addTrack(t, stream); });
    const offer = await pc1.createOffer();
    await pc1.setLocalDescription(offer);
    await pc2.setRemoteDescription(offer);
    for (const candidate of pending2.splice(0)) await pc2.addIceCandidate(candidate);
    const answer = await pc2.createAnswer();
    await pc2.setLocalDescription(answer);
    await pc1.setRemoteDescription(answer);
    for (const candidate of pending1.splice(0)) await pc1.addIceCandidate(candidate);
    report('negotiated', true);
    return {
      pc1: pc1, pc2: pc2, remote: remote,
      stats: async function () {
        const s = {bytesSent: 0, bytesReceived: 0, framesDecoded: 0, framesEncoded: 0, packetsLost: 0, audioBytesReceived: 0, codecs: []};
        (await pc1.getStats()).forEach(function (r) {
          if (r.type === 'outbound-rtp') { s.bytesSent += r.bytesSent || 0; if (r.kind === 'video') s.framesEncoded += r.framesEncoded || 0; }
        });
        const st2 = await pc2.getStats();
        st2.forEach(function (r) {
          if (r.type === 'inbound-rtp') {
            s.bytesReceived += r.bytesReceived || 0; s.packetsLost += r.packetsLost || 0;
            if (r.kind === 'video') { s.framesDecoded += r.framesDecoded || 0; s.frameWidth = r.frameWidth; s.frameHeight = r.frameHeight; }
            if (r.kind === 'audio') s.audioBytesReceived += r.bytesReceived || 0;
            if (r.codecId && st2.get(r.codecId)) s.codecs.push(st2.get(r.codecId).mimeType);
          }
          if (r.type === 'candidate-pair' && r.state === 'succeeded' && r.nominated) {
            s.rtt = r.currentRoundTripTime;
            const local = st2.get(r.localCandidateId), remote = st2.get(r.remoteCandidateId);
            s.pair = (local ? local.address + ':' + local.port : '?') + '>' + (remote ? remote.address + ':' + remote.port : '?');
          }
        });
        s.signalled = signalled.slice();
        return s;
      },
      close: function () { pc1.close(); pc2.close(); }
    };
  }
};
