// The page asks (through cs.js) to set up or take back what an extension can set up at run time.
const block = (id, what) => ({ id, priority: 1, action: { type: 'block' }, condition: { urlFilter: 'dew-state=' + what, resourceTypes: ['xmlhttprequest'] } });
chrome.runtime.onMessage.addListener((m, sender, reply) => {
  if (m && m.registered) { reply({ ok: true, from: sender.tab ? 'tab' : 'none' }); return; }
  // Where the last set-up is (a test's look when one doesn't answer).
  if (m && m.where) { reply({ step: self.__dewStep || 'none' }); return; }
  // A pause for the sender's tab alone (as a blocker's "pause on this tab"), or a narrower allow for it, or taken back.
  if (m && m.tabPause !== undefined) {
    const rule = m.tabPause === 'narrow'
      ? { id: 77, priority: 1, action: { type: 'allow' }, condition: { tabIds: [sender.tab.id], urlFilter: 'dew-only-this' } }
      : { id: 77, priority: 1, action: { type: 'allowAllRequests' }, condition: { tabIds: [sender.tab.id], resourceTypes: ['main_frame', 'sub_frame'] } };
    chrome.declarativeNetRequest.updateSessionRules({ removeRuleIds: [77], addRules: m.tabPause ? [rule] : [] })
      .then(() => reply({ ok: true, tab: sender.tab.id }), (e) => reply({ error: String(e) }));
    return true;
  }
  if (!m || !m.state) return;
  const on = m.state === 'on';
  (async () => {
    self.__dewStep = 'dynamic';
    await chrome.declarativeNetRequest.updateDynamicRules({ removeRuleIds: [1], addRules: on ? [block(1, 'dynamic')] : [] });
    self.__dewStep = 'session';
    await chrome.declarativeNetRequest.updateSessionRules({ removeRuleIds: [2], addRules: on ? [block(2, 'session')] : [] });
    self.__dewStep = 'rulesets';
    await chrome.declarativeNetRequest.updateEnabledRulesets(on ? { enableRulesetIds: ['later'] } : { disableRulesetIds: ['later'] });
    // The static rules turned off: rule 1 unless the page names others; taken back, both are on again.
    self.__dewStep = 'static rules';
    await chrome.declarativeNetRequest.updateStaticRules(on ? { rulesetId: 'base', disableRuleIds: m.off || [1] } : { rulesetId: 'base', enableRuleIds: [1, 2] });
    self.__dewStep = 'scripts';
    const registered = await chrome.scripting.getRegisteredContentScripts();
    if (registered.length) await chrome.scripting.unregisterContentScripts();
    if (on) await chrome.scripting.registerContentScripts([{ id: 'registered', matches: ['<all_urls>'], js: ['registered.js'], runAt: 'document_end' }]);
    self.__dewStep = 'done';
    return { ok: true };
  })().then(reply, (e) => reply({ error: String(e && e.message || e) }));
  return true;
});
