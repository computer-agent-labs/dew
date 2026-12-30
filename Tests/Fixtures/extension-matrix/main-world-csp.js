// Says whether eval is refused here, and frames the same page once.
try { (0, eval)('1'); document.documentElement.dataset.eval = 'allowed'; } catch { document.documentElement.dataset.eval = 'refused'; }
if (window === top) {
  const frame = document.createElement('iframe');
  frame.src = location.pathname + '?frame';
  document.body.append(frame);
}
