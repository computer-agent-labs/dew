const rows = document.querySelectorAll('button');
for (const b of rows) {
  b.addEventListener('click', () => window.parent.postMessage({pmFill: b.id + '@example.com'}, '*'));
}
// Focus moved into the menu: its first row takes it, so Enter picks it.
window.addEventListener('focus', () => rows[0].focus());
