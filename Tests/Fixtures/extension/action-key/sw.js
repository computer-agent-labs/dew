// A named command (chrome.commands.onCommand) stays Chromium's: it shows on the action's badge.
chrome.commands.onCommand.addListener((name) => {
  if (name === 'ping') chrome.action.setBadgeText({text: 'cmd'});
});
