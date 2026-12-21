// Listens to pages' requests, as password managers do for HTTP sign-ins: with its site access withheld, Chrome holds
// these back until the page is reloaded once the extension is allowed there.
chrome.webRequest.onBeforeRequest.addListener(() => {}, {urls: ['<all_urls>'], types: ['main_frame', 'sub_frame']})
