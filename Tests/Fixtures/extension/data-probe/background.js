// What a typical extension does on its first run: note the install, write defaults only where it has none.
chrome.runtime.onInstalled.addListener(async (details) => {
  const s = await chrome.storage.local.get(['settings', 'installs']);
  const patch = {installs: (s.installs || []).concat([details.reason])};
  if (!s.settings) patch.settings = {theme: 'default'};
  await chrome.storage.local.set(patch);
});
