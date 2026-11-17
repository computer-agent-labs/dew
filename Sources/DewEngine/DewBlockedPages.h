// Chromium's own pages that fail to open in Dew: chrome:// pages that quit Dew fail like a
// page that doesn't exist.
//
// Some `chrome://` pages expect the Chrome dialog or side panel that hosts them to set them up first, and abort the
// whole browser process with a fatal check when they're opened in a page instead (`history_sync_optin_ui.cc:165 Check
// failed: initialize_handler_callback_`). Chromium turns them away itself: every profile gets the list as its URL
// blocklist (`policy.url_blocklist`, written by Dew as a plain preference, so no policy and nothing "managed"), and a
// navigation to one fails like any other (ERR_BLOCKED_BY_ADMINISTRATOR): Chromium's error page at its address, a real
// history entry, the page before it unloaded, Dew's card over it.
//
// A `chrome-untrusted://` page is the exception: Chromium builds a page's controller when its navigation starts,
// before the blocklist is asked, and lens-overlay aborts right there. Only Dew's own loads can reach one (Chromium
// refuses them to extensions and web pages, and sends a chrome:// page's navigation to about:blank#blocked), so
// `-[DewBrowser loadURL:]` and browser creation send it to `chrome://<host>`: no such page, blocklisted, so it fails
// the same way. (A Chromium patch dropping the page's registration would let it keep its own address.)
//
// Header-only and Foundation-only, so DewEngineTests checks it without CEF, and Swift (E2E) reads the same list.
// To block every Chromium page later, the blocklist becomes `chrome://*` and `chrome-untrusted://*`, with the pages to
// keep in `policy.url_allowlist` (`chrome://extensions` at least: `dew://extensions` is Chromium's page,
// `EnginePages`).
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// The net error a blocked page fails with (net::ERR_BLOCKED_BY_ADMINISTRATOR): Dew's card for it says "Dew can't open
/// this page…" (`ErrorPageContent`), in a mini-window too, and nothing retries it (`ErrorAutoRetry`).
static const int DewBlockedPageNetError = -22;

/// The blocked pages, each as `scheme://host` (lowercase, no path): the hosts' pages, their subpages and queries too.
static inline NSArray<NSString*>* DewBlockedEnginePageAddresses(void) {
  static NSArray<NSString*>* list;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    list = @[
      // Abort the browser process (Chromium fatal check), CEF 154 and 156: each expects its Chrome dialog.
      @"chrome://history-sync-optin",
      @"chrome://managed-user-profile-notice",
      @"chrome://profile-customization",
      @"chrome://shopping-insights-side-panel.top-chrome",
      @"chrome://signin-dice-web-intercept.top-chrome",
      @"chrome://signout-confirmation",
      @"chrome://sync-confirmation",
      @"chrome://unexportable-keys-internals",
      @"chrome-untrusted://lens-overlay",
      // Froze Dew once (54 minutes, Bluetooth devices nearby).
      @"chrome://bluetooth-internals",
    ];
  });
  return list;
}

static NSString* const DewUntrustedPageScheme = @"chrome-untrusted";

/// What Dew's own loads open instead of `scheme://host` (canonical: lowercase, as Chromium reads the address): the
/// `chrome://` stand-in of a blocked chrome-untrusted:// page, or nil to load the address as it is.
static inline NSString* _Nullable DewBlockedPageStandIn(NSString* scheme, NSString* host) {
  if (![scheme isEqualToString:DewUntrustedPageScheme] || host.length == 0) {
    return nil;
  }
  NSString* address = [NSString stringWithFormat:@"%@://%@", scheme, host];
  return [DewBlockedEnginePageAddresses() containsObject:address] ? [@"chrome://" stringByAppendingString:host] : nil;
}

/// The profiles' URL blocklist (`policy.url_blocklist`, Chromium's URLBlocklist filter format): the pages, and the
/// chrome:// stand-ins of the chrome-untrusted:// ones.
static inline NSArray<NSString*>* DewEngineURLBlocklist(void) {
  NSMutableArray<NSString*>* filters = [NSMutableArray array];
  for (NSString* address in DewBlockedEnginePageAddresses()) {
    [filters addObject:address];
    NSURLComponents* parts = [NSURLComponents componentsWithString:address];
    NSString* standIn = parts ? DewBlockedPageStandIn(parts.scheme ?: @"", parts.host ?: @"") : nil;
    if (standIn) {
      [filters addObject:standIn];
    }
  }
  return filters;
}

NS_ASSUME_NONNULL_END
