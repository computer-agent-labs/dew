# Tweaks change a website or give its buttons a shortcut
keywords: remove hide element banner section distracting clutter undo unhide restore missing button custom site shortcut key press next bigger text font dark zoom pull request merged close rule when automatic automatically move folder workspace tell me notify notification needs you

To hide an item, open its page, use [[command:hideOnPage]] and point at the part you want to hide. This changes what you see on the site. It doesn't delete the item from the website.

For anything else, ask Dew Agent while you're on the page: "make the text bigger on this site", "I want a shortcut for the next button", "close my pull requests after they're merged", "when an order says Delivered, move it to my Done folder", "tell me when this says Changes requested". Dew Agent shows what the tweak does before you keep it. A tweak works on the whole site in every workspace, unless you ask for this workspace only. A button's shortcut can be a single key, like N. It beats the site's own, but not Dew's.

A tweak that closes or moves pages waits until you've left the page, and its message has Undo. It can move a page to a workspace, a folder, or a folder in a workspace. If the folder isn't there, Dew makes it.

A tweak that tells you about a page shows a card at the top right of Dew, or a notification when you're in another app. It goes when you look at the page. The page has to be open in Dew: Dew looks at it about once a minute, and doesn't reload it. For a GitHub pull request, Dew also asks GitHub whether it's open, merged or closed. On other sites, if news only shows after a reload, Dew sees it after the page loads again.

If you don't get notifications, allow them for Dew in System Settings › Notifications, and check that Do Not Disturb is off.

A tweak that waits for words on a page watches one spot, like an order's status, not the whole page. If Dew Agent isn't sure which spot you mean, it asks you.

Use [[command:showTweaks]] to review what you've changed. Settings › Tweaks appears once you have a tweak. If a site looks broken, try [[command:turnOffAllTweaks]] to check whether a tweak is responsible.
