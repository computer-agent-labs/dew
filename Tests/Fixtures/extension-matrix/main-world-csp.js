// Says whether eval is refused here, replaces it, and frames the same page once.
try { (0, eval)('1'); document.documentElement.dataset.eval = 'allowed'; } catch { document.documentElement.dataset.eval = 'refused'; }
// Then answers for eval itself: a script sent through it in any form would answer this, not its own value.
window.eval = () => 'the page answered for eval';
if (window === top) {
  const frame = document.createElement('iframe');
  frame.src = location.pathname + '?frame';
  document.body.append(frame);
}
