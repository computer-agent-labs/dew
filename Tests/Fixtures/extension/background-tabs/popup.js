// Opens a tab, then goes on working: each step reaches the service worker while the popup lives.
window.openTab = async (options) => {
  await chrome.tabs.create(options);
  for (let step = 1; step <= 5; step++) {
    await new Promise((done) => setTimeout(done, 100));
    chrome.runtime.sendMessage({step});
  }
};
