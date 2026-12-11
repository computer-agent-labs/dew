// Marks the page as reached (WebKit pages run Chromium's extensions), and passes the page's ping to the service worker.
const mark = () => { if (document.documentElement) document.documentElement.dataset.wkxProbe = 'cs'; };
mark();
document.addEventListener('DOMContentLoaded', mark);
window.addEventListener('message', (event) => {
  if (event.source !== window || !event.data || event.data.wkx !== 'ping') return;
  chrome.runtime.sendMessage({ ping: true }).then(
    (reply) => { document.documentElement.dataset.wkxReply = (reply && reply.pong) || 'empty'; },
    (error) => { document.documentElement.dataset.wkxReply = 'error: ' + error; });
});
