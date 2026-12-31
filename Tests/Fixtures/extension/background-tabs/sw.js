// What Chrome told the extension of its tabs since it was last asked.
let events = [];
chrome.tabs.onCreated.addListener((tab) => events.push(`created ${tab.active} made ${tab.id}`));
chrome.tabs.onActivated.addListener((info) => events.push(`activated made ${info.tabId}`));
chrome.runtime.onMessage.addListener((message, _, answer) => {
  if (message.step) { events.push(`popup ${message.step}`); return; }
  if (message !== 'events') return;
  answer(events);
  events = [];
});
