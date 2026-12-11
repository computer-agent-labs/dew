// Each run of the action counts on its badge.
let clicks = 0;
chrome.action.onClicked.addListener(() => {
  clicks += 1;
  chrome.action.setBadgeText({text: String(clicks)});
});
