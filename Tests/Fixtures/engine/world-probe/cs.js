// Runs in this extension's isolated world (own globals, shared DOM). Publishes what this world sees into a DOM
// attribute the page can read: whether window.dew exists here and whether Dew user scripts ran here
// (the self-test's scripts append to window.__dewWorldUS in whichever world they run).
(function () {
  const report = () => {
    let bridge;
    try { bridge = typeof window.dew; } catch (e) { bridge = 'error: ' + e; }
    document.documentElement.setAttribute('data-sgworld-cs',
      JSON.stringify({bridge: bridge, us: window.__dewWorldUS || '', id: chrome.runtime.id}));
  };
  // document_idle is after DOMContentLoaded; wait one more task so document-end scripts had every chance to run here.
  setTimeout(report, 50);
})();
