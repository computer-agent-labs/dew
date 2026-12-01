const rows = document.querySelectorAll('button');
for (const b of rows) {
  b.addEventListener('click', () => window.parent.postMessage({pmFill: b.id + '@example.com'}, '*'));
}
// Focus moved into the menu: its first row takes it, so Enter picks it.
window.addEventListener('focus', () => rows[0].focus());
// Any press or key that reaches this page, for tests that check an agent's input never did.
for (const type of ['mousedown', 'keydown']) {
  addEventListener(type, () => { document.documentElement.dataset.input = (document.documentElement.dataset.input || '') + type[0]; }, true);
}
