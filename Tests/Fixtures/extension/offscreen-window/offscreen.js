const tell = (seen) => chrome.runtime.sendMessage({seen});
addEventListener('message', (e) => {
  if (e.data && e.data.answer) tell({answer: e.data.answer});
  if (e.data && e.data.seen) tell(e.data.seen);
});
chrome.runtime.onMessage.addListener((m) => {
  if (!m.open) return;
  const {url, site, plain} = m.open;
  if (site) {
    const frame = document.createElement('iframe');
    frame.onload = () => frame.contentWindow.postMessage({open: url, plain}, '*');
    frame.src = site;
    document.body.append(frame);
    return;
  }
  const w = window.open(url, 'provider', plain ? '' : 'popup,width=500,height=600');
  tell({made: !!w});
  const timer = w && setInterval(() => { if (w.closed) { clearInterval(timer); tell({closed: true}); } }, 50);
});
