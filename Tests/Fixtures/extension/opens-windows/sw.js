// The side panel's page turns this on, so a click on the extension opens the panel in place of the popup.
chrome.runtime.onMessage.addListener((m) => {
  if ('panelOnClick' in m) chrome.sidePanel.setPanelBehavior({openPanelOnActionClick: m.panelOnClick});
});
