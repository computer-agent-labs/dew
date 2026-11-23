// DewEngineCore: activation tracking, content settings, profile data, async shutdown, startup self-check.
#import "DewInternal.h"
#include "DewQuitMarks.h"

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

namespace {

// Chrome's permission types for a getUserMedia request; none when it shares the screen (that prompt is always shown).
std::vector<cef_content_setting_types_t> DeviceSettingTypes(DewMediaKinds kinds) {
  std::vector<cef_content_setting_types_t> types;
  if (kinds & (DewMediaScreenVideo | DewMediaScreenAudio)) {
    return types;
  }
  if (kinds & DewMediaCamera) {
    types.push_back(CEF_CONTENT_SETTING_TYPE_MEDIASTREAM_CAMERA);
  }
  if (kinds & DewMediaMicrophone) {
    types.push_back(CEF_CONTENT_SETTING_TYPE_MEDIASTREAM_MIC);
  }
  return types;
}

DewMediaKinds DeviceKind(cef_content_setting_types_t type) {
  return type == CEF_CONTENT_SETTING_TYPE_MEDIASTREAM_CAMERA ? DewMediaCamera : DewMediaMicrophone;
}

bool IsOffTheRecordContext(CefRefPtr<CefRequestContext> context) {
  return !context->IsGlobal() && dew::IsOffTheRecordCachePath(context->GetCachePath());
}

// Camera / microphone settings changed by the app (Website settings), per profile and site (`MediaRevisionKey`): a
// prompt answered before such a change must not record over it (a change in another profile doesn't count).
NSMutableDictionary<NSString*, NSNumber*>* MediaSettingRevisions() {
  static NSMutableDictionary* revisions = [NSMutableDictionary dictionary];
  return revisions;
}

NSString* MediaProfileKey(DewProfileKind kind, NSString* profileID) {
  return [NSString stringWithFormat:@"%ld:%@", (long)kind, profileID ?: @""];
}

NSString* MediaRevisionKey(DewProfileKind kind, NSString* profileID, NSString* site) {
  return [NSString stringWithFormat:@"%@|%@", MediaProfileKey(kind, profileID), site];
}

// A host without "www." (camera / microphone settings of a site's row cover both).
NSString* MediaRowHost(NSURL* url) {
  NSString* host = url.host.lowercaseString;
  return [host hasPrefix:@"www."] ? [host substringFromIndex:4] : host;
}

}  // namespace

std::string dew::MediaSiteURL(NSURL* url) {
  NSString* scheme = url.scheme.lowercaseString;
  if ([scheme isEqualToString:@"blob"]) {
    return MediaSiteURL([NSURL URLWithString:url.resourceSpecifier]);  // blob:https://site/uuid: the site's origin
  }
  NSString* host = url.host.lowercaseString;
  if (!host.length || !([scheme isEqualToString:@"https"] || [scheme isEqualToString:@"http"])) {
    return "";
  }
  if ([host containsString:@":"] && ![host hasPrefix:@"["]) {
    host = [NSString stringWithFormat:@"[%@]", host];  // IPv6 literal
  }
  NSString* port = url.port ? [NSString stringWithFormat:@":%@", url.port] : @"";
  return ToStd([NSString stringWithFormat:@"%@://%@%@/", scheme, host, port]);
}

@implementation DewEngineCore (Extras)

+ (BOOL)isGhostWindow:(NSWindow*)window {
  return DewIsGhostWindow(window);
}

+ (BOOL)asksExtensionPrompts {
  return DewEngineAsksExtensionPrompts();
}

+ (NSInteger)viewsDialogWindowsMade {
  return DewViewsDialogWindowsMade();
}

+ (BOOL)viewsDialogWatcherInstalled {
  return DewViewsDialogWatcherInstalled();
}

+ (NSInteger)unintendedGhostKeyCount {
  return DewUnintendedGhostKeyCount();
}

+ (void)setForeignLayoutBurstLimitForTesting:(NSInteger)limit {
  DewSetForeignLayoutBurstLimit(limit);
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
  // Private Chromium classes the ghost-window reparenting depends on (CEF 154 and 156).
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
  [self writeContentSetting:setting origin:origin value:value ifCurrently:nil profile:kind profileID:profileID];
}

- (void)clearContentSetting:(DewContentSetting)setting
                     origin:(NSURL*)origin
                ifCurrently:(DewContentSettingValue)current
                    profile:(DewProfileKind)kind
                  profileID:(NSString*)profileID {
  [self writeContentSetting:setting
                     origin:origin
                      value:DewContentSettingValueDefault
                ifCurrently:@(current)
                    profile:kind
                  profileID:profileID];
}

// The app's settings for a site. Camera / microphone also reach the origins of that site that asked for them or were set
// in the profile (`mediaOrigins`): a row covers https://host and https://www.host, an answer may be on http or a port.
- (void)writeContentSetting:(DewContentSetting)setting
                     origin:(NSURL*)origin
                      value:(DewContentSettingValue)value
                ifCurrently:(NSNumber*)current
                    profile:(DewProfileKind)kind
                  profileID:(NSString*)profileID {
  CefRefPtr<CefRequestContext> context = [self existingRequestContextForKind:kind profileID:profileID];
  BOOL media = setting == DewContentSettingCamera || setting == DewContentSettingMicrophone;
  NSMutableArray<NSURL*>* origins = [NSMutableArray arrayWithObject:origin];
  if (media) {
    [self noteMediaOrigin:MediaSiteURL(origin) profile:kind profileID:profileID];
  }
  NSSet<NSString*>* known = media ? [[self mediaOrigins][MediaProfileKey(kind, profileID)] copy] : nil;
  NSString* rowHost = MediaRowHost(origin);
  for (NSString* site in known) {
    NSURL* url = [NSURL URLWithString:site];
    if (url && [MediaRowHost(url) isEqualToString:rowHost] && MediaSiteURL(url) != MediaSiteURL(origin)) {
      [origins addObject:url];
    }
  }
  for (NSURL* o in origins) {
    std::string url = ToStd(o.absoluteString);
    NSString* site = media ? ToNS(MediaSiteURL(o)) : nil;
    if (site.length) {
      NSString* key = MediaRevisionKey(kind, profileID, site);
      MediaSettingRevisions()[key] = @(MediaSettingRevisions()[key].unsignedIntegerValue + 1);
    }
    if (!context || (current && context->GetContentSetting(url, url, DewCefContentSettingType(setting)) !=
                                    DewCefContentSettingValue((DewContentSettingValue)current.integerValue))) {
      continue;
    }
    context->SetContentSetting(url, url, DewCefContentSettingType(setting), DewCefContentSettingValue(value));
  }
}

- (void)reconcileContentSetting:(DewContentSetting)setting
                         origin:(NSURL*)origin
                          value:(DewContentSettingValue)value
                        profile:(DewProfileKind)kind
                      profileID:(NSString*)profileID {
  CefRefPtr<CefRequestContext> context = [self existingRequestContextForKind:kind profileID:profileID];
  if (setting == DewContentSettingCamera || setting == DewContentSettingMicrophone) {
    [self noteMediaOrigin:MediaSiteURL(origin) profile:kind profileID:profileID];
  }
  std::string url = ToStd(origin.absoluteString);
  cef_content_setting_types_t type = DewCefContentSettingType(setting);
  if (!context || context->GetContentSetting(url, url, type) == DewCefContentSettingValue(value)) {
    return;
  }
  // A site row's "Ask me first" doesn't take back an Allow this time only (patch 0033): that answer is newer than the row
  // (an edit of the row ends it, through the editor), and writing "ask" would end it mid-visit, asking again on a call's
  // next getUserMedia. Allow and Never still go through (Never: Chrome ends the one-time grant).
  if ((value == DewContentSettingValueAsk || value == DewContentSettingValueDefault) &&
      [self contentSettingIsAllowedOnce:setting origin:origin profile:kind profileID:profileID]) {
    return;
  }
  context->SetContentSetting(url, url, type, DewCefContentSettingValue(value));
}

- (BOOL)contentSettingIsAllowedOnce:(DewContentSetting)setting
                             origin:(NSURL*)origin
                            profile:(DewProfileKind)kind
                          profileID:(NSString*)profileID {
  if ((setting != DewContentSettingCamera && setting != DewContentSettingMicrophone) || !AllowOnceSupported()) {
    return NO;
  }
  DewMediaKinds media = setting == DewContentSettingCamera ? DewMediaCamera : DewMediaMicrophone;
  for (DewBrowser* b in [self allBrowsers]) {
    // Any page of the profile reaches its settings.
    if (!b.isClosed && DewBrowserIsInProfile(b, kind, profileID)) {
      return (MediaAllowedOnce(b.cefBrowser, ToStd(origin.absoluteString)) & media) != 0;
    }
  }
  return NO;
}

- (NSUInteger)mediaSettingRevisionForSite:(const std::string&)siteURL
                                  profile:(DewProfileKind)kind
                                profileID:(NSString*)profileID {
  return MediaSettingRevisions()[MediaRevisionKey(kind, profileID, ToNS(siteURL))].unsignedIntegerValue;
}

- (DewContentSettingValue)contentSetting:(DewContentSetting)setting
                                 origin:(NSURL*)origin
                                profile:(DewProfileKind)kind
                              profileID:(NSString*)profileID {
  std::string url = ToStd(origin.absoluteString);
  CefRefPtr<CefRequestContext> context = [self existingRequestContextForKind:kind profileID:profileID];
  switch (context ? context->GetContentSetting(url, url, DewCefContentSettingType(setting)) : CEF_CONTENT_SETTING_VALUE_DEFAULT) {
    case CEF_CONTENT_SETTING_VALUE_ALLOW: return DewContentSettingValueAllow;
    case CEF_CONTENT_SETTING_VALUE_BLOCK: return DewContentSettingValueBlock;
    case CEF_CONTENT_SETTING_VALUE_ASK: return DewContentSettingValueAsk;
    default: return DewContentSettingValueDefault;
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

// MARK: Camera / microphone permissions

- (DewMediaKinds)mediaKinds:(DewMediaKinds)kinds
                    setTo:(DewContentSettingValue)value
                  siteURL:(const std::string&)siteURL
                  context:(CefRefPtr<CefRequestContext>)context {
  DewMediaKinds matching = 0;
  if (!context || siteURL.empty()) {
    return matching;
  }
  for (cef_content_setting_types_t type : DeviceSettingTypes(kinds)) {
    if (context->GetContentSetting(siteURL, siteURL, type) == DewCefContentSettingValue(value)) {
      matching |= DeviceKind(type);
    }
  }
  return matching;
}

- (void)recordMediaDecision:(BOOL)allowed
                      kinds:(DewMediaKinds)kinds
                    siteURL:(const std::string&)siteURL
                    context:(CefRefPtr<CefRequestContext>)context
                   remember:(BOOL)remember
                    profile:(DewProfileKind)kind
                  profileID:(NSString*)profileID {
  std::vector<cef_content_setting_types_t> types = DeviceSettingTypes(kinds);
  if (!context || siteURL.empty() || types.empty() || (!allowed && !remember)) {
    return;
  }
  for (cef_content_setting_types_t type : types) {
    context->SetContentSetting(siteURL, siteURL, type,
                               allowed ? CEF_CONTENT_SETTING_VALUE_ALLOW : CEF_CONTENT_SETTING_VALUE_BLOCK);
  }
  [self noteMediaOrigin:siteURL profile:kind profileID:profileID];
  Log("media permission %s: camera=%d microphone=%d %s", LogAddress(IsOffTheRecordContext(context), siteURL).c_str(),
      (kinds & DewMediaCamera) != 0, (kinds & DewMediaMicrophone) != 0, allowed ? "allowed" : "blocked");
}

// Origins that asked for the camera / microphone or had them set, per profile (`MediaProfileKey`): any of them may hold
// a setting of its own. Never dropped while the profile lives (a reset of one kind leaves the other's); persistent
// profiles' are saved (Chrome keeps their settings across launches), private ones' go with their context.
// Read from the open account's profiles folder when first asked for (`forgetMediaOrigins` at a switch).
static NSMutableDictionary<NSString*, NSMutableSet<NSString*>*>* g_mediaOrigins;

- (void)forgetMediaOrigins {
  g_mediaOrigins = nil;
}

- (NSMutableDictionary<NSString*, NSMutableSet<NSString*>*>*)mediaOrigins {
  if (![self accountFilesPath]) {
    return [NSMutableDictionary dictionary];  // no account open: nothing read, nothing kept
  }
  NSMutableDictionary<NSString*, NSMutableSet<NSString*>*>* __strong& origins = g_mediaOrigins;
  if (!origins) {
    origins = [NSMutableDictionary dictionary];
    NSDictionary* saved = [NSDictionary dictionaryWithContentsOfURL:[self mediaOriginsFile]];
    for (NSString* key in saved) {
      if ([key isKindOfClass:NSString.class] && [saved[key] isKindOfClass:NSArray.class]) {
        origins[key] = [NSMutableSet setWithArray:saved[key]];
      }
    }
  }
  return origins;
}

- (NSURL*)mediaOriginsFile {
  NSString* files = [self accountFilesPath];
  return files ? [NSURL fileURLWithPath:[files stringByAppendingPathComponent:@"dew-media-origins.plist"]] : nil;
}

- (void)noteMediaOrigin:(const std::string&)siteURL profile:(DewProfileKind)kind profileID:(NSString*)profileID {
  NSString* site = ToNS(siteURL);
  NSString* key = MediaProfileKey(kind, profileID);
  NSMutableDictionary<NSString*, NSMutableSet<NSString*>*>* origins = [self mediaOrigins];
  if (!site.length || [origins[key] containsObject:site]) {
    return;
  }
  origins[key] = origins[key] ?: [NSMutableSet set];
  [origins[key] addObject:site];
  if (kind != DewProfileKindIncognito) {
    [self saveMediaOrigins];
  }
}

- (void)saveMediaOrigins {
  NSString* privatePrefix = MediaProfileKey(DewProfileKindIncognito, nil);
  NSMutableDictionary<NSString*, NSArray<NSString*>*>* saved = [NSMutableDictionary dictionary];
  [[self mediaOrigins] enumerateKeysAndObjectsUsingBlock:^(NSString* key, NSMutableSet<NSString*>* origins, BOOL*) {
    if (origins.count && ![key hasPrefix:privatePrefix]) {
      saved[key] = [origins.allObjects sortedArrayUsingSelector:@selector(compare:)];
    }
  }];
  if (NSURL* file = [self mediaOriginsFile]) {
    [saved writeToURL:file error:nil];
  }
}

- (void)forgetMediaOriginsOfPrivateProfile:(NSString*)profileID {
  [[self mediaOrigins] removeObjectForKey:MediaProfileKey(DewProfileKindIncognito, profileID)];
}

// MARK: Browsing data

- (void)clearCookiesForProfile:(DewProfileKind)kind
                     profileID:(NSString*)profileID
                    completion:(void (^)(BOOL cleared))completion {
  CefRefPtr<CefRequestContext> context = [self existingRequestContextForKind:kind profileID:profileID];
  CefRefPtr<CefCookieManager> manager = context ? context->GetCookieManager(nullptr) : nullptr;
  class Flushed : public CefCompletionCallback {
   public:
    explicit Flushed(void (^done)(BOOL)) : done_(done) {}
    void OnComplete() override {
      void (^done)(BOOL) = done_;
      dispatch_async(dispatch_get_main_queue(), ^{ done(YES); });
    }

   private:
    void (^done_)(BOOL);
    IMPLEMENT_REFCOUNTING(Flushed);
  };
  class Deleted : public CefDeleteCookiesCallback {
   public:
    Deleted(CefRefPtr<CefCookieManager> manager, void (^done)(BOOL)) : manager_(manager), done_(done) {}
    void OnComplete(int count) override {
      // Flush the same manager, even if another account's profile has opened in the meantime.
      if (count < 0 || !manager_->FlushStore(new Flushed(done_))) {
        void (^done)(BOOL) = done_;
        dispatch_async(dispatch_get_main_queue(), ^{ done(NO); });
      }
    }

   private:
    CefRefPtr<CefCookieManager> manager_;
    void (^done_)(BOOL);
    IMPLEMENT_REFCOUNTING(Deleted);
  };
  if (!manager || !manager->DeleteCookies(CefString(), CefString(), new Deleted(manager, completion))) {
    completion(NO);
  }
}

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
    [self clearCookiesForProfile:kind profileID:profileID completion:^(BOOL cleared) { step(); }];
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
    __block BOOL cookiesDone = NO;  // the visitor's destructor reports even when VisitAllCookies refuses
    void (^cookiesOnce)(void) = ^{
      if (!cookiesDone) {
        cookiesDone = YES;
        step();
      }
    };
    if (!cookies || !cookies->VisitAllCookies(new Visitor(since.timeIntervalSince1970, cookiesOnce))) {
      cookiesOnce();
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
  if (kind == DewProfileKindShared && BrowserPipe::Get()->IsReady() && !self.settings.accountProfile) {
    for (NSString* o in origins) {
      std::string params = "{\"origin\":\"" + ToStd(o) + "\",\"storageTypes\":\"all\"}";
      BrowserPipe::Get()->Send("Storage.clearDataForOrigin", params, "", nullptr);
    }
  } else if (kind == DewProfileKindShared) {
    // The browser pipe's Storage domain is Chromium's global profile; an account's shared profile is cleared through
    // one of its own pages.
    DewBrowser* page = nil;
    for (DewBrowser* b in [self allBrowsers]) {
      if (DewBrowserIsInProfile(b, kind, profileID) && !b.isInternal) {
        page = b;
        break;
      }
    }
    for (NSString* o in origins) {
      NSString* params = [NSString stringWithFormat:@"{\"origin\":\"%@\",\"storageTypes\":\"all\"}", o];
      [page executeDevToolsMethod:@"Storage.clearDataForOrigin" paramsJSON:params completion:^(NSString*, NSString*){}];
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
  __block BOOL called = NO;  // the visitor's destructor reports even when VisitAllCookies refuses
  void (^once)(NSInteger) = ^(NSInteger deleted) {
    if (!called) {
      called = YES;
      completion(deleted);
    }
  };
  if (!cookies || !cookies->VisitAllCookies(new Visitor([wanted copy], once))) {
    once(0);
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
  // Cookies and cache now; the whole folder (site storage too) at the next launch.
  __weak DewEngineCore* weakSelf = self;
  [self clearBrowsingDataImpl:kind
                    profileID:profileID
                        since:nil
                   completion:^{
                     [weakSelf setProfileFolder:profileID deleted:YES];
                     completion();
                   }];
}

// MARK: Async shutdown

- (void)shutdownWithCompletion:(void (^)(void))completion {
  if (self.isShutDown) {
    completion();
    return;
  }
  dew::QuitMark("engine.shutdownStart");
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
      dew::QuitMark("engine.closingDone");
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
