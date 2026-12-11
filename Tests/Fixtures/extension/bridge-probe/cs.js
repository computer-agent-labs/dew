// Marks a page it runs on: a stand-in's page must stay unmarked.
const mark = () => { if (document.documentElement) document.documentElement.dataset.bridgeProbe = 'cs'; };
mark();
document.addEventListener('DOMContentLoaded', mark);
// On a normal (Chromium) page: say so to the worker, and answer its message.
chrome.runtime.onMessage.addListener((m, sender, reply) => { if (m && m.hello) reply('normal-cs'); });
chrome.runtime.sendMessage({ normalHello: true }).catch(() => {});
