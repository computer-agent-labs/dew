// DewEngineCore: activation tracking, content settings, profile data, async shutdown, startup self-check.
#import "DewInternal.h"

#include "include/cef_cookie.h"
#include "include/cef_parser.h"

using namespace dew;

@interface DewEngineCore (ExtrasPrivate)
@end

static NSMutableDictionary<NSString*, DewBrowser*>* CurrentBrowsers() {
  static NSMutableDictionary* d = [NSMutableDictionary dictionary];
  return d;
}

/// Chrome's last-active browser is tracked per profile. Every private page has an OTR profile of its own, so the
/// incognito ones are one group here (the previous private page resigns like any other page of a profile).
static NSString* ProfileKey(DewProfileKind kind, NSString* profileID) {
  if (kind == DewProfileKindIncognito) {
    return @"incognito";
  }
  return [NSString stringWithFormat:@"%ld:%@", (long)kind, profileID ?: @""];
}

@implementation DewEngineCore (Extras)

+ (BOOL)isGhostWindow:(NSWindow*)window {
  return DewIsGhostWindow(window);
}

+ (NSInteger)unintendedGhostKeyCount {
  return DewUnintendedGhostKeyCount();
}

- (void)browserActivated:(DewBrowser*)browser {
  NSString* key = ProfileKey(browser.profileKind, browser.profileIdentifier);
  DewBrowser* previous = CurrentBrowsers()[key];
  if (previous && previous != browser) {
    [previous resignCurrent];
  }
  CurrentBrowsers()[key] = browser;
}

- (void)browserUnregistered:(DewBrowser*)browser {
  // A closed browser must not stay referenced here (it holds its request context: a private page's OTR profile
  // would never be released).
  NSString* key = ProfileKey(browser.profileKind, browser.profileIdentifier);
  if (CurrentBrowsers()[key] == browser) {
    [CurrentBrowsers() removeObjectForKey:key];
  }
}

// MARK: Self-check

- (NSArray<NSString*>*)selfCheckFailures {
  static NSArray* failures = nil;
  if (failures) {
    return failures;
  }
  NSMutableArray* f = [NSMutableArray array];
  // Private Chromium classes the ghost-window reparenting depends on (pinned CEF 154).
  for (NSString* cls in @[ @"ViewsCompositorSuperview", @"WebContentsViewCocoa", @"RenderWidgetHostViewCocoa",
                           @"BridgedContentView", @"NativeWidgetMacNSWindow" ]) {
    if (!NSClassFromString(cls)) {
      [f addObject:[NSString stringWithFormat:@"missing class %@", cls]];
    }
  }
  Class delegateClass = NSClassFromString(@"ViewsNSWindowDelegate");
  if (!delegateClass || ![delegateClass instancesRespondToSelector:NSSelectorFromString(@"onWindowOrderChanged:")]) {
    [f addObject:@"ViewsNSWindowDelegate -onWindowOrderChanged: missing"];
  }
  failures = [f copy];
  return failures;
}

// MARK: Content settings

- (void)setContentSetting:(DewContentSetting)setting
                   origin:(NSURL*)origin
                    value:(DewContentSettingValue)value
                  profile:(DewProfileKind)kind
                profileID:(NSString*)profileID {
  std::string url = ToStd(origin.absoluteString);
  CefRefPtr<CefRequestContext> context = [self existingRequestContextForKind:kind profileID:profileID];
  if (context) {
    context->SetContentSetting(url, url, DewCefContentSettingType(setting), DewCefContentSettingValue(value));
  }
}

cef_content_setting_types_t DewCefContentSettingType(DewContentSetting setting) {
  switch (setting) {
    case DewContentSettingCamera: return CEF_CONTENT_SETTING_TYPE_MEDIASTREAM_CAMERA;
    case DewContentSettingMicrophone: return CEF_CONTENT_SETTING_TYPE_MEDIASTREAM_MIC;
    case DewContentSettingGeolocation: return CEF_CONTENT_SETTING_TYPE_GEOLOCATION;
    case DewContentSettingNotifications: return CEF_CONTENT_SETTING_TYPE_NOTIFICATIONS;
    case DewContentSettingAutoplay: return CEF_CONTENT_SETTING_TYPE_AUTOPLAY;
    case DewContentSettingPopups: return CEF_CONTENT_SETTING_TYPE_POPUPS;
    case DewContentSettingAds: return CEF_CONTENT_SETTING_TYPE_ADS;
    case DewContentSettingJavaScript: return CEF_CONTENT_SETTING_TYPE_JAVASCRIPT;
    case DewContentSettingClipboard: return CEF_CONTENT_SETTING_TYPE_CLIPBOARD_READ_WRITE;
    case DewContentSettingScreenCapture: return CEF_CONTENT_SETTING_TYPE_DISPLAY_CAPTURE;
  }
  return CEF_CONTENT_SETTING_TYPE_NOTIFICATIONS;
}

cef_content_setting_values_t DewCefContentSettingValue(DewContentSettingValue value) {
  return value == DewContentSettingValueAllow   ? CEF_CONTENT_SETTING_VALUE_ALLOW
         : value == DewContentSettingValueBlock ? CEF_CONTENT_SETTING_VALUE_BLOCK
         : value == DewContentSettingValueAsk   ? CEF_CONTENT_SETTING_VALUE_ASK
                                               : CEF_CONTENT_SETTING_VALUE_DEFAULT;
}

// MARK: Browsing data

- (void)clearBrowsingDataImpl:(DewProfileKind)kind
                    profileID:(NSString*)profileID
                        since:(NSDate*)since
                   completion:(void (^)(void))completion {
  CefRefPtr<CefRequestContext> ctx = [self existingRequestContextForKind:kind profileID:profileID];
  if (!ctx) {
    completion();  // a private page's context that is already gone: nothing left to clear
    return;
  }
  __block int remaining = 2;
  void (^step)(void) = ^{
    if (--remaining == 0) {
      completion();
    }
  };
  class Done : public CefCompletionCallback {
   public:
    explicit Done(void (^b)(void)) : b_(b) {}
    void OnComplete() override {
      void (^b)(void) = b_;
      dispatch_async(dispatch_get_main_queue(), b);
    }

   private:
    void (^b_)(void);
    IMPLEMENT_REFCOUNTING(Done);
  };
  // Cookies: all, or only those created since `since`.
  CefRefPtr<CefCookieManager> cookies = ctx->GetCookieManager(nullptr);
  if (!since) {
    class Deleted : public CefDeleteCookiesCallback {
     public:
      explicit Deleted(void (^b)(void)) : b_(b) {}
      void OnComplete(int n) override {
        void (^b)(void) = b_;
        dispatch_async(dispatch_get_main_queue(), b);
      }

     private:
      void (^b_)(void);
      IMPLEMENT_REFCOUNTING(Deleted);
    };
    if (!cookies || !cookies->DeleteCookies(CefString(), CefString(), new Deleted(step))) {
      step();
    }
  } else {
    class Visitor : public CefCookieVisitor {
     public:
      Visitor(double since, void (^done)(void)) : since_(since), done_(done) {}
      ~Visitor() override {
        void (^b)(void) = done_;
        dispatch_async(dispatch_get_main_queue(), b);
      }
      bool Visit(const CefCookie& cookie, int count, int total, bool& deleteCookie) override {
        double created = (double)cookie.creation.val / 1000000.0 - 11644473600.0;
        deleteCookie = created >= since_;
        return true;
      }

     private:
      double since_;
      void (^done_)(void);
      IMPLEMENT_REFCOUNTING(Visitor);
    };
    if (!cookies || !cookies->VisitAllCookies(new Visitor(since.timeIntervalSince1970, step))) {
      step();
    }
  }
  ctx->ClearHttpCache(new Done(step));
  // Site storage (localStorage, IndexedDB, service workers, cache storage) of every origin currently open.
  NSMutableSet* origins = [NSMutableSet set];
  for (DewBrowser* b in [self allBrowsers]) {
    if (DewBrowserIsInProfile(b, kind, profileID) && b.url.host) {
      [origins addObject:[NSString stringWithFormat:@"%@://%@%@", b.url.scheme, b.url.host, b.url.port ? [NSString stringWithFormat:@":%@", b.url.port] : @""]];
    }
  }
  if (kind == DewProfileKindShared && BrowserPipe::Get()->IsReady()) {
    for (NSString* o in origins) {
      std::string params = "{\"origin\":\"" + ToStd(o) + "\",\"storageTypes\":\"all\"}";
      BrowserPipe::Get()->Send("Storage.clearDataForOrigin", params, "", nullptr);
    }
  }
}

- (void)deleteWebsiteDataForSites:(NSArray<NSString*>*)sites
                          profile:(DewProfileKind)kind
                        profileID:(NSString*)profileID
                       completion:(void (^)(NSInteger deletedCookies))completion {
  NSMutableSet<NSString*>* wanted = [NSMutableSet set];
  for (NSString* site in sites) {
    [wanted addObject:site.lowercaseString];
  }
  // Storage of the sites' origins, through any page of this profile.
  DewBrowser* page = nil;
  for (DewBrowser* b in [self allBrowsers]) {
    if (DewBrowserIsInProfile(b, kind, profileID)) {
      page = b;
      break;
    }
  }
  for (NSString* site in wanted) {
    for (NSString* origin in @[ [@"https://" stringByAppendingString:site], [@"https://www." stringByAppendingString:site],
                                [@"http://" stringByAppendingString:site], [@"http://www." stringByAppendingString:site] ]) {
      NSString* params = [NSString stringWithFormat:@"{\"origin\":\"%@\",\"storageTypes\":\"all\"}", origin];
      [page executeDevToolsMethod:@"Storage.clearDataForOrigin" paramsJSON:params completion:^(NSString* result, NSString* error){}];
    }
  }
  // Cookies whose domain belongs to one of the sites.
  class Visitor : public CefCookieVisitor {
   public:
    Visitor(NSSet<NSString*>* sites, void (^done)(NSInteger)) : sites_(sites), done_(done) {}
    ~Visitor() override {
      void (^b)(NSInteger) = done_;
      NSInteger n = deleted_;
      dispatch_async(dispatch_get_main_queue(), ^{ b(n); });
    }
    bool Visit(const CefCookie& cookie, int count, int total, bool& deleteCookie) override {
      NSString* domain = [ToNS(CefString(&cookie.domain)).lowercaseString
          stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"."]];
      for (NSString* site in sites_) {
        if ([domain isEqualToString:site] || [domain hasSuffix:[@"." stringByAppendingString:site]]) {
          deleteCookie = true;
          deleted_++;
          break;
        }
      }
      return true;
    }

   private:
    NSSet<NSString*>* sites_;
    void (^done_)(NSInteger);
    NSInteger deleted_ = 0;
    IMPLEMENT_REFCOUNTING(Visitor);
  };
  CefRefPtr<CefRequestContext> context = [self existingRequestContextForKind:kind profileID:profileID];
  CefRefPtr<CefCookieManager> cookies = context ? context->GetCookieManager(nullptr) : nullptr;
  if (!cookies || !cookies->VisitAllCookies(new Visitor([wanted copy], completion))) {
    completion(0);
  }
}

- (void)deleteProfileData:(DewProfileKind)kind profileID:(NSString*)profileID completion:(void (^)(void))completion {
  if (kind == DewProfileKindShared) {
    [self clearBrowsingDataImpl:kind profileID:nil since:nil completion:completion];
    return;
  }
  for (DewBrowser* b in [self allBrowsers]) {
    if (DewBrowserIsInProfile(b, kind, profileID)) {
      [b close:YES];
    }
  }
  if (kind == DewProfileKindIncognito) {
    completion();  // its context is released once those browsers are gone
    return;
  }
  [self clearBrowsingDataImpl:kind
                    profileID:profileID
                        since:nil
                   completion:^{
                     // The on-disk directory is removed at the next launch if Chromium still holds files open.
                     completion();
                   }];
}

// MARK: Async shutdown

- (void)shutdownWithCompletion:(void (^)(void))completion {
  if (self.isShutDown) {
    completion();
    return;
  }
  // Same steps as -shutdown, but Chromium is pumped by the normal run loop (terminateLater / async callers).
  const double deadline = NowMs() + 6000;
  __weak DewEngineCore* weakSelf = self;
  __block void (^poll)(void);
  void (^pollBlock)(void) = ^{
    DewEngineCore* s = weakSelf;
    if (!s || s.isShutDown) {  // idempotent: a second caller (or the willTerminate safety net) already finished
      completion();
      poll = nil;
      return;
    }
    // Under NSTerminateLater AppKit runs NSModalPanelRunLoopMode; Chromium closes widgets with
    // -performSelector:afterDelay: (default mode), so pump the default mode too or ghosts never close.
    PumpDrain(0.015);
    if ([s shutdownStepQuiescent] || NowMs() > deadline) {
      [s shutdownFinish];
      completion();
      poll = nil;
      return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_MSEC), dispatch_get_main_queue(), poll);
  };
  poll = pollBlock;
  dispatch_async(dispatch_get_main_queue(), poll);
}

// MARK: Browser-level DevTools

- (BOOL)hasBrowserPipe {
  return BrowserPipe::Get()->IsReady();
}

- (void)browserDevToolsMethod:(NSString*)method
                   paramsJSON:(NSString*)paramsJSON
                    sessionID:(NSString*)sessionID
                   completion:(void (^)(NSString*, NSString*))completion {
  void (^done)(NSString*, NSString*) = [completion copy];
  BrowserPipe::Get()->Send(ToStd(method), ToStd(paramsJSON), ToStd(sessionID), [done](bool ok, const std::string& json) {
    NSString* s = [[NSString alloc] initWithBytes:json.data() length:json.size() encoding:NSUTF8StringEncoding];
    if (ok) {
      done(s, nil);
    } else {
      done(nil, s ?: @"error");
    }
  });
}

@end
