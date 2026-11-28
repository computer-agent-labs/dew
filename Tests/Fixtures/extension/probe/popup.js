// Action popup: reports what chrome.tabs.query({active, currentWindow}) returns (active-tab semantics), and opens a
// tab when a page asked it to.
(async function () {
  const cur = await chrome.tabs.query({active: true, currentWindow: true});
  let w = null;
  try { w = await chrome.windows.getCurrent(); } catch (e) {}
  const r = {
    t: Date.now(),
    cur: cur.map(function (t) { return {id: t.id, url: t.url, title: t.title}; }),
    currentWindow: w ? {id: w.id, type: w.type} : null,
    popupSize: {w: innerWidth, h: innerHeight}
  };
  // A tab the popup opens (a password manager's "Launch site"), when a page asked for one (`popup-open-tab`): where
  // Chrome put it (incognito, window) and its id, which the page can then look up (`tab-url`).
  const ask = await chrome.storage.local.get('popupOpenTab');
  if (ask.popupOpenTab) {
    await chrome.storage.local.remove('popupOpenTab');
    try {
      const t = await chrome.tabs.create({url: ask.popupOpenTab});
      r.created = {id: t.id, windowId: t.windowId, incognito: t.incognito};
    } catch (e) {
      r.created = {error: e.message};
    }
  }
  document.getElementById('o').textContent = JSON.stringify(r, null, 1);
  await chrome.storage.local.set({popupResult: r});
  const s = await chrome.storage.local.get('fixtureOrigin');
  if (s.fixtureOrigin) {
    try { await fetch(s.fixtureOrigin + '/__report?key=ext.popup', {method: 'POST', body: JSON.stringify(r)}); } catch (e) {}
  }
})();
