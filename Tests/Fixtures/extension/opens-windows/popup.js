// What became of the window: `made` (window.open gave one), `answer` (what it posted back), `closed`.
window.seen = {};
addEventListener('message', (e) => { if (e.data && e.data.answer) seen.answer = e.data.answer; });
// `closing`: the popup closes itself in the same turn. `later`: the window opens blank and gets its address after that, as a page that has to ask for the address first does.
window.openWindow = (url, {sized, later, closing}) => {
  seen = {};
  const w = window.open(later ? 'about:blank' : url, 'provider', sized ? 'popup,width=500,height=600' : '');
  if (closing) window.close();
  seen.made = !!w;
  if (!w) return;
  if (later) setTimeout(() => { w.location.href = url; }, later);
  const timer = setInterval(() => { if (w.closed) { clearInterval(timer); seen.closed = true; } }, 50);
};
// Where its links go. What a window opened from one posts back is in `seen.answer`, as for window.open.
window.setLinks = (url) => {
  seen = {};
  for (const a of document.querySelectorAll('a')) a.href = url;
};
