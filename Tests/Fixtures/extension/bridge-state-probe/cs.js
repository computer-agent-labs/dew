// The page asks by window message; the answer goes on the root element's dataset.
window.addEventListener('message', (event) => {
  if (event.source !== window || !event.data || !event.data.dewState) return;
  chrome.runtime.sendMessage({ state: event.data.dewState, off: event.data.off }).then(
    (r) => { document.documentElement.dataset.dewStateSet = JSON.stringify(r); },
    (e) => { document.documentElement.dataset.dewStateSet = JSON.stringify({ error: String(e) }); });
});
window.addEventListener('message', (event) => {
  if (event.source !== window || !event.data || event.data.dewTabPause === undefined) return;
  chrome.runtime.sendMessage({ tabPause: event.data.dewTabPause }).then(
    (r) => { document.documentElement.dataset.dewTabPauseSet = JSON.stringify(r); },
    (e) => { document.documentElement.dataset.dewTabPauseSet = JSON.stringify({ error: String(e) }); });
});
document.documentElement.dataset.dewStateProbe = 'yes';
