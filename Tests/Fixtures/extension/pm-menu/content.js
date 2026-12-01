// Stands in for a password manager's in-page menu (Bitwarden, 1Password, Dashlane): when a login field takes the focus,
// a closed shadow root holds an iframe of the extension's own page under it. ArrowDown in the field moves the focus into
// the menu (as Bitwarden's does); a row pressed, by click or Enter, fills the field from here.
// In every frame (all_frames): a frame's state goes to the top page too (`data-frame-pm-…`), where a test can read it.
(function () {
  let frame = null;
  function report(key, value) {
    document.documentElement.dataset[key] = value;
    if (window.top !== window) { try { window.top.postMessage({pmFrame: {key, value}}, '*'); } catch (e) {} }
  }
  window.addEventListener('message', (e) => {
    if (!e.data || !e.data.pmFrame) return;
    const k = e.data.pmFrame.key;
    document.documentElement.dataset['frame' + k[0].toUpperCase() + k.slice(1)] = e.data.pmFrame.value;
  });
  // Where the login field is (it runs at document_idle: the page is in).
  const field0 = document.querySelector('input[autocomplete~=username]');
  if (field0) { const r = field0.getBoundingClientRect(); report('pmField', JSON.stringify([r.left, r.top, r.width, r.height])); }
  function show(field) {
    if (frame) return;
    const host = document.createElement('div');
    const root = host.attachShadow({mode: 'closed'});
    frame = document.createElement('iframe');
    frame.src = chrome.runtime.getURL('menu.html');
    const r = field.getBoundingClientRect();
    frame.style.cssText = `position:fixed;left:${r.left}px;top:${r.bottom + 4}px;width:260px;height:110px;border:0;z-index:2147483647;background:#fff`;
    root.appendChild(frame);
    document.documentElement.appendChild(host);
    report('pmMenuAt', JSON.stringify([Math.round(r.left), Math.round(r.bottom + 4)]));
    report('pmMenu', 'shown');
  }
  window.addEventListener('message', (e) => {
    if (!e.data || e.data.pmFill === undefined) return;
    const u = document.querySelector('input[autocomplete~=username]');
    if (u) { u.value = e.data.pmFill; u.dispatchEvent(new Event('input', {bubbles: true})); }
    report('pmFilled', e.data.pmFill);
  });
  // The page can close it ({pmClose: true}), as a manager's menu closes when its field loses the focus.
  window.addEventListener('message', (e) => {
    if (!e.data || !e.data.pmClose || !frame) return;
    frame.getRootNode().host.remove();
    frame = null;
    report('pmMenu', 'closed');
  });
  // A click on a field that already has the focus opens it too, as managers' menus do.
  document.addEventListener('click', (e) => {
    const t = e.target;
    if (t && t.tagName === 'INPUT' && (t.autocomplete || '').includes('username')) show(t);
  }, true);
  document.addEventListener('focusin', (e) => {
    const t = e.target;
    if (t && t.tagName === 'INPUT' && (t.autocomplete || '').includes('username')) show(t);
  });
  document.addEventListener('keydown', (e) => {
    document.documentElement.dataset.pmKey = e.key + ' on ' + (e.target && e.target.tagName) + (frame ? ' with menu' : '');
    if (e.key === 'ArrowDown' && frame && e.target && e.target.tagName === 'INPUT') {
      e.preventDefault();
      frame.focus();
      document.documentElement.dataset.pmFocus = document.activeElement === frame.getRootNode().host ? 'menu' : String(document.activeElement && document.activeElement.tagName);
    }
  }, true);
})();
