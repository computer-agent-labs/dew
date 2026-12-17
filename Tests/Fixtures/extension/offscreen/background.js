// Opens the offscreen document when the worker starts (install, and each load after a stop), once.
async function open() {
  if (await chrome.offscreen.hasDocument()) return;
  await chrome.offscreen.createDocument({
    url: 'offscreen.html',
    reasons: ['DOM_PARSER'],
    justification: 'A document that stays open in the extension\'s process.'
  });
}
open();
