// Injected into a tab open before the extension: marks the page, asks the worker with what its namespace says, and
// evaluates to its address (the injection's result).
document.documentElement.dataset.botRan = 'yes';
const namespace = { id: chrome.runtime.id, url: chrome.runtime.getURL('cover.js'), name: chrome.runtime.getManifest().name,
                    greeting: chrome.i18n.getMessage('greeting', ['Dew']), incognito: chrome.extension.inIncognitoContext };
chrome.runtime.sendMessage({ covered: location.href }).then(
  (answer) => { document.documentElement.dataset.botAnswer = JSON.stringify({ answer, namespace }); },
  (error) => { document.documentElement.dataset.botAnswer = 'error: ' + error.message; });
location.href;
