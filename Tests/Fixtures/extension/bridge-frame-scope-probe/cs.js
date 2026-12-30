// In a subframe: tell the worker its frame, and go where the top asks (a navigation the extension's own script makes).
if (window !== top) {
  chrome.runtime.sendMessage({ frame: location.href });
  window.addEventListener('message', (e) => { if (e.data && e.data.dewGoTo) location.href = e.data.dewGoTo; });
} else {
  const marks = document.documentElement.dataset;
  marks.dewScopeRan = '[]';
  window.addEventListener('message', (e) => {
    const d = e.data || {};
    // What ran where (the injected function says so), and the framed page's outline (any CSS inserted there).
    if (d.dewScopeRanIn) marks.dewScopeRan = JSON.stringify(JSON.parse(marks.dewScopeRan).concat([d.dewScopeRanIn]));
    if (d.dewScopeOutline) marks.dewScopeOutline = d.dewScopeOutline + ' ' + d.from;
    if (d.dewScopeLeave) for (const f of document.querySelectorAll('iframe')) f.contentWindow.postMessage({ dewGoTo: d.dewScopeLeave }, '*');
    if (d.dewMainWorldAsk) chrome.runtime.sendMessage({ mainWorld: true }).then((r) => { marks.dewMainWorld = JSON.stringify(r); });
    if (d.dewScopeAsk) chrome.runtime.sendMessage({ ask: true }).then((r) => { marks.dewScopeAnswer = JSON.stringify(r); },
      (err) => { marks.dewScopeAnswer = JSON.stringify({ error: String(err) }); });
  });
  marks.dewScopeProbe = 'yes';
  // Last: where requestIdleCallback is off (released WebKit) and nothing supplies it, this throws.
  cancelIdleCallback(requestIdleCallback(() => { marks.dewIdleCancelled = 'ran'; }));
  requestIdleCallback(() => { marks.dewIdle = marks.dewIdleCancelled ? 'wrong' : 'ran'; });
}
