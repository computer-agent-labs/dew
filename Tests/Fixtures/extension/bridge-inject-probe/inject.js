// Injected on a click: tells the worker the page's title, and marks the page with the answer.
chrome.runtime.sendMessage({ injected: document.title }).then(
  (answer) => { document.documentElement.dataset.bipAnswer = JSON.stringify(answer); },
  (error) => { document.documentElement.dataset.bipAnswer = 'error: ' + error.message; });
