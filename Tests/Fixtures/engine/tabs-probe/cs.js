// Tells the extension which tab it runs in (sender.tab.id must equal the id tabs.create returned).
chrome.runtime.sendMessage({type: 'tabs-probe-hello', url: location.href}).catch(() => {});
