// Every time it starts (installed, enabled again, a relaunch), as a password manager's "make it the default" setting does
// once it's on: the browser's own password saving off, held by this extension.
chrome.privacy.services.passwordSavingEnabled.set({ value: false })
