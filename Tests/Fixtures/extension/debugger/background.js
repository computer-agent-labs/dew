// Attaches to the page whose URL has `debugger-target` once it has loaded (no hash: the hash is the report). On Chrome's
// cancel ("canceled_by_user") it tries again once, as an extension that wants the page back does. What it heard goes
// into the page's hash: `attached`, `detached` (the reason), `retry` ("ok" or Chrome's error) and `other` (whether
// Target.attachToTarget reached the page with `debugger-other`). A page with `debugger-create` has it open a page of its
// own (`chrome.tabs.create`, `nav/b.html?opened-by-extension`) and attach to it in the create callback, before Dew has
// that page: `created` ("ok" or Chrome's error) goes into the creating page's hash.
const TARGET = 'debugger-target';
const OTHER = 'debugger-other';
const CREATE = 'debugger-create';
// Creating pages already handled: a load can report "complete" more than once before the hash is written.
const creators = new Set();
const report = {};

function show(tabId) {
  const hash = Object.entries(report).map(([k, v]) => k + '=' + encodeURIComponent(v)).join('&');
  chrome.tabs.get(tabId, (tab) => {
    if (chrome.runtime.lastError || !tab || !tab.url) return;
    chrome.tabs.update(tabId, { url: tab.url.split('#')[0] + '#' + hash });
  });
}

async function reachOther(tabId) {
  try {
    const { targetInfos } = await chrome.debugger.sendCommand({ tabId }, 'Target.getTargets');
    const other = (targetInfos || []).find((t) => t.type === 'page' && t.url.includes(OTHER));
    if (!other) return 'none listed';
    await chrome.debugger.sendCommand({ tabId }, 'Target.attachToTarget', { targetId: other.targetId, flatten: true });
    return 'ok';
  } catch (e) {
    return 'refused: ' + (e && e.message ? e.message : e);
  }
}

async function attach(tabId, key) {
  try {
    await chrome.debugger.attach({ tabId }, '1.3');
    report[key] = 'ok';
    if (key === 'attached') report.other = await reachOther(tabId);
  } catch (e) {
    report[key] = e && e.message ? e.message : String(e);
  }
  show(tabId);
}

function createAndAttach(fromTabId, fromURL) {
  const url = new URL('/nav/b.html?opened-by-extension', fromURL).href;
  chrome.tabs.create({ url, active: false }, async (tab) => {
    if (chrome.runtime.lastError || !tab) {
      report.created = chrome.runtime.lastError ? chrome.runtime.lastError.message : 'no tab';
    } else {
      try {
        await chrome.debugger.attach({ tabId: tab.id }, '1.3');
        report.created = 'ok';
      } catch (e) {
        report.created = e && e.message ? e.message : String(e);
      }
    }
    show(fromTabId);
  });
}

chrome.tabs.onUpdated.addListener((tabId, info, tab) => {
  if (info.status !== 'complete' || !tab.url || tab.url.includes('#')) return;
  if (tab.url.includes(TARGET)) {
    for (const k of Object.keys(report)) delete report[k];
    attach(tabId, 'attached');
  } else if (tab.url.includes(CREATE) && !creators.has(tabId)) {
    creators.add(tabId);
    for (const k of Object.keys(report)) delete report[k];
    createAndAttach(tabId, tab.url);
  }
});

chrome.debugger.onDetach.addListener((source, reason) => {
  if (source.tabId === undefined) return;
  report.detached = reason;
  if (reason === 'canceled_by_user') {
    setTimeout(() => attach(source.tabId, 'retry'), 200);
  } else {
    show(source.tabId);
  }
});
