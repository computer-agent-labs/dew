// Extension management for the shared profile (M-E3).
//
// There is no CEF C++ API to list/enable/disable/uninstall extensions (the Alloy CefExtension API is gone).
// We use Chrome's own management WebUI: an internal, never-shown Chrome-style browser on chrome://extensions,
// driven through page-level DevTools (CefBrowserHost::ExecuteDevToolsMethod — no debugging port):
//   chrome.developerPrivate.getExtensionsInfo / onItemStateChanged (→ Runtime.addBinding → change events),
//   chrome.management.setEnabled / uninstall, chrome.developerPrivate.loadUnpacked (its folder chooser is
//   answered by the engine with the requested path).
// Manifests and icons are read from the profile directory (Extensions/<id>/<version>_0, or the unpacked path).
// Action popups are hosted in a normal DewBrowser ("hosted" presentation) whose renderer gets a shim so
// chrome.tabs.query({currentWindow|lastFocusedWindow}) / windows.getCurrent resolve to the target tab.
#import "DewInternal.h"

#include <dlfcn.h>

#include "DewExtensionPromptMatch.h"

using namespace dew;

static NSArray<DewExtensionInfo*>* g_extensions = @[];
static NSMutableDictionary<NSString*, NSDictionary*>* g_manifests = nil;  // id -> manifest
static NSMutableDictionary<NSString*, NSString*>* g_paths = nil;          // id -> directory
static NSMutableDictionary<NSString*, NSString*>* g_locations = nil;      // id -> developerPrivate location
static NSMutableDictionary<NSString*, id>* g_actionDefaultIcons = nil;    // id -> NSData or NSNull (cached default_icon PNG)
static BOOL g_listValid = NO;                                             // last listing succeeded
static DewBrowser* g_manager = nil;
static BOOL g_managerReady = NO;
// Alloy-style chrome://extensions lacks chrome.developerPrivate (measured on CEF 154), so internal browsers are
// Chrome style unless DEW_ENGINE_MANAGER_ALLOY=1 (then falls back after ~4.5 s if the APIs are missing).
BOOL DewInternalBrowsersUseAlloy = NO;
static NSMutableArray<void (^)(BOOL)>* g_waiters = nil;
// "Allow in Incognito" per extension from the last listing: 1 on, 0 off, -1 not changeable.
static NSMutableDictionary<NSString*, NSNumber*>* g_incognito = nil;

// A private page's popup or side panel gets the real page (no stand-in) when the extension sees it: the engine has
// Chromium patch 0052 and the extension is allowed in incognito, and active there, in the page's profile (the shared
// one's from its listing, a separate one's from the allow that just ran). One that isn't (loaded from the command line,
// or the allow couldn't run) keeps the stand-in, as without the patch.
static BOOL DewExtensionSeesPrivatePage(NSString* identifier, NSString* privateParent) {
  if (!dew::ExtensionsSeePrivatePages()) {
    return NO;
  }
  return privateParent.length ? dew::IsolatedExtensionAllowedInIncognito(privateParent, identifier)
                              : g_incognito[identifier].intValue == 1;
}
static BOOL g_incognitoUpdating = NO;

// Chromium patch 0014's exports: extension side panels shown by the app (all null without the patch). UI thread only.
struct SidePanelExports {
  void (*setHandlers)(void (*handler)(int request, int browserID, const char* extensionID, int scope),
                      void (*optionsHandler)(const char* extensionID, int browserID)) = nullptr;
  // 1 a panel (URL into `out`, `*pageSpecific`), 0 none or disabled there, -1 unknown page / extension.
  int (*options)(int browserID, const char* extensionID, char* out, size_t outSize, int* pageSpecific) = nullptr;
  int (*opensOnAction)(int browserID, const char* extensionID) = nullptr;  // 1 / 0 / -1
  bool (*didChange)(int browserID, const char* extensionID, int pageSpecific, const char* url, bool opened) = nullptr;
};

static const SidePanelExports& SidePanelPatch() {
  static const SidePanelExports exports = [] {
    SidePanelExports e;
    void* handle = FrameworkImage();
    if (!handle) {
      return e;
    }
    e.setHandlers = (void (*)(void (*)(int, int, const char*, int), void (*)(const char*, int)))
        dew::EngineExport(handle, "extension_side_panel_set_handlers");
    e.options = (int (*)(int, const char*, char*, size_t, int*))
        dew::EngineExport(handle, "extension_side_panel_options");
    e.opensOnAction = (int (*)(int, const char*))dew::EngineExport(handle, "extension_side_panel_opens_on_action");
    e.didChange = (bool (*)(int, const char*, int, const char*, bool))
        dew::EngineExport(handle, "extension_side_panel_did_change");
    if (!e.setHandlers || !e.options || !e.opensOnAction || !e.didChange) {
      e = SidePanelExports();
    }
    return e;
  }();
  return exports;
}

// The page an extension's side panel request is about. A hosted popup or panel asking (sidePanel.open() from the
// popup's button): the page it is for.
static DewBrowser* _Nullable SidePanelPage(DewEngineCore* engine, int browserID) {
  DewBrowser* tab = [engine browserForCefIdentifier:browserID];
  if (tab.extensionTargetTabId) {
    tab = [engine browserForCefIdentifier:(int)tab.extensionTargetTabId];
  }
  return tab.isInternal || tab.isClosed ? nil : tab;
}

// Chrome asks for an extension's side panel (patch 0014): never inside Chrome's call (the API answers at once).
static void OnExtensionSidePanelRequest(int request, int browserID, const char* extensionID, int scope) {
  NSString* identifier = extensionID ? @(extensionID) : @"";
  dispatch_async(dispatch_get_main_queue(), ^{
    DewEngineCore* engine = [DewEngineCore current];
    DewBrowser* tab = SidePanelPage(engine, browserID);
    Log("extension side panel request %d (%s, scope %d) on browser %d%s", request, identifier.UTF8String, scope, browserID,
        tab ? "" : ": no page");
    id<DewEngineDelegate> delegate = engine.delegate;
    if (tab && identifier.length &&
        [delegate respondsToSelector:@selector(engine:extensionSidePanelRequest:extension:forTab:scope:)]) {
      [delegate engine:engine extensionSidePanelRequest:request extension:identifier forTab:tab scope:scope];
    }
  });
}

static void OnExtensionSidePanelOptionsChange(const char* extensionID, int browserID) {
  NSString* identifier = extensionID ? @(extensionID) : @"";
  dispatch_async(dispatch_get_main_queue(), ^{
    DewEngineCore* engine = [DewEngineCore current];
    DewBrowser* tab = browserID ? SidePanelPage(engine, browserID) : nil;
    id<DewEngineDelegate> delegate = engine.delegate;
    if (identifier.length && [delegate respondsToSelector:@selector(engine:extensionSidePanelOptionsDidChange:forTab:)]) {
      [delegate engine:engine extensionSidePanelOptionsDidChange:identifier forTab:tab];
    }
  });
}

static void InstallExtensionSidePanelHandlers() {
  static BOOL installed = NO;
  if (installed) {
    return;
  }
  installed = YES;
  if (SidePanelPatch().setHandlers) {
    SidePanelPatch().setHandlers(&OnExtensionSidePanelRequest, &OnExtensionSidePanelOptionsChange);
  } else {
    Log("extension side panels: no patch 0014 exports; Chrome's own side panel (hidden in Dew's windows)");
  }
}

@implementation DewEngineCore (Extensions)

// MARK: Management page

- (void)withManagementPage:(void (^)(DewBrowser* page))block {
  if (self.isQuitting || self.isShutDown) {
    block(nil);
    return;
  }
  if (g_manager && g_managerReady && !g_manager.isClosed) {
    block(g_manager);
    return;
  }
  if (!g_waiters) {
    g_waiters = [NSMutableArray array];
  }
  [g_waiters addObject:^(BOOL ok) {
    block(ok ? g_manager : nil);
  }];
  if (g_manager && !g_manager.isClosed) {
    return;  // already starting
  }
  [self startManagementPage];
}

static NSMutableSet<NSString*>* ProfilesWithExtensions(void) {
  static NSMutableSet<NSString*>* profiles = [NSMutableSet set];
  return profiles;
}

static void NoteProfileMayHaveExtensions(DewEngineCore* engine) {
  NSString* profileDir = [engine sharedProfilePath];
  if (profileDir.length) {
    [ProfilesWithExtensions() addObject:profileDir];
  }
}

- (void)startManagementPage {
  NoteProfileMayHaveExtensions(self);
  g_managerReady = NO;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    DewInternalBrowsersUseAlloy = getenv("DEW_ENGINE_MANAGER_ALLOY") != nullptr;
  });
  g_manager = [[DewBrowser alloc] initWithEngine:self
                                    profileKind:DewProfileKindShared
                                      profileID:nil
                                 requestContext:[self requestContextForKind:DewProfileKindShared profileID:nil]
                                         active:NO
                                       internal:YES];
  [self registerBrowser:g_manager];
  // An account's shared profile loads asynchronously (Chromium's global one is ready from the start).
  DewBrowser* page = g_manager;
  [self whenProfileReady:DewProfileKindShared
               profileID:nil
                     run:^{
                       if (!page.isClosed) {
                         [page createWithURL:[NSURL URLWithString:@"chrome://extensions/"] extraInfo:nullptr];
                       }
                     }];
  [self pollManagementReady:0];
}

- (void)pollManagementReady:(int)attempt {
  __weak DewEngineCore* weakSelf = self;
  [g_manager evaluateJavaScript:@"typeof chrome !== 'undefined' && !!chrome.developerPrivate && !!chrome.management"
                    userGesture:NO
                     completion:^(NSString* json, NSString* error) {
                       DewEngineCore* s = weakSelf;
                       if (!s) {
                         return;
                       }
                       if ([json isEqualToString:@"true"]) {
                         g_managerReady = YES;
                         DewBrowser* mgr = g_manager;
                         [s installManagementObserverWithCompletion:^{
                           DewEngineCore* s2 = weakSelf;
                           if (s2 && g_manager == mgr) {
                             [s2 flushWaiters:YES];
                           }
                         }];
                         return;
                       }
                       if (attempt == 30 && DewInternalBrowsersUseAlloy && g_manager && !g_manager.isClosed &&
                           !getenv("DEW_ENGINE_MANAGER_ALLOY_ONLY")) {
                         // Alloy-style page without the extension WebUI APIs: fall back to a Chrome-style page.
                         Log("extensions: management page not ready as Alloy style (%s); retrying Chrome style",
                             error.UTF8String ?: json.UTF8String ?: "");
                         DewInternalBrowsersUseAlloy = NO;
                         DewBrowser* old = g_manager;
                         g_manager = nil;
                         [old close:YES];
                         [s startManagementPage];
                         return;
                       }
                       if (attempt > 80) {
                         Log("extensions: chrome://extensions management page not ready (%s)", error.UTF8String ?: "");
                         [s flushWaiters:NO];
                         return;
                       }
                       dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
                         [weakSelf pollManagementReady:attempt + 1];
                       });
                     }];
}

- (void)flushWaiters:(BOOL)ok {
  NSArray* waiters = [g_waiters copy];
  [g_waiters removeAllObjects];
  for (void (^w)(BOOL) in waiters) {
    w(ok);
  }
}

- (void)installManagementObserverWithCompletion:(nullable void (^)(void))completion {
  __weak DewEngineCore* weakSelf = self;
  static BOOL scheduled = NO;
  [g_manager setDevToolsEventHandler:^(NSString* method, NSString* params) {
    if (![method isEqualToString:@"Runtime.bindingCalled"] || ![params containsString:@"__dewExtChanged"]) {
      return;
    }
    if (scheduled) {
      return;  // coalesce bursts (an install fires several state changes)
    }
    scheduled = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 250 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
      scheduled = NO;
      [weakSelf refreshExtensionsWithCompletion:^{
        DewEngineCore* s = weakSelf;
        [s.delegate engineExtensionsDidChange:s];
      }];
    });
  }];
  DewBrowser* mgr = g_manager;
  [mgr executeDevToolsMethod:@"Runtime.enable"
                  paramsJSON:nil
                  completion:^(NSString*, NSString*) {
                    [mgr executeDevToolsMethod:@"Runtime.addBinding"
                                    paramsJSON:@"{\"name\":\"__dewExtChanged\"}"
                                    completion:^(NSString*, NSString*) {
                                      [mgr evaluateJavaScript:@"chrome.developerPrivate.onItemStateChanged.addListener("
                                                               "e => __dewExtChanged(JSON.stringify({id: e.item_id, "
                                                               "type: e.event_type}))); true"
                                                  userGesture:NO
                                                   completion:^(NSString*, NSString*) {
                                                     if (completion) {
                                                       completion();
                                                     }
                                                   }];
                                    }];
                  }];
}

// Fast conservative check on the shared profile directory so profiles with zero user-installed extensions don't pay
// ~55–80 MB (ghost CefWindow + Viz Display + WebUI renderer + permanent DevTools Runtime.enable session) on every
// launch just to discover an empty list. Any non-component extension entry, unpacked --load-extension flag, non-empty
// Extensions/ directory, or unreadable prefs file falls through to starting g_manager as before.
static BOOL ProfileMayHaveExtensions(DewEngineCore* engine) {
  if (getenv("DEW_ENGINE_EAGER_EXTENSIONS") != nullptr) {
    return YES;
  }
  if (engine.settings.unpackedExtensions.count > 0) {
    return YES;
  }
  NSString* profileDir = [engine sharedProfilePath];
  if (!profileDir.length) {
    return YES;
  }
  if ([ProfilesWithExtensions() containsObject:profileDir]) {
    return YES;
  }
  NSFileManager* fm = NSFileManager.defaultManager;
  NSString* extDir = [profileDir stringByAppendingPathComponent:@"Extensions"];
  BOOL isDir = NO;
  if ([fm fileExistsAtPath:extDir isDirectory:&isDir] && isDir) {
    NSError* err = nil;
    NSArray<NSString*>* entries = [fm contentsOfDirectoryAtPath:extDir error:&err];
    if (err) {
      return YES;
    }
    for (NSString* entry in entries) {
      if (![entry hasPrefix:@"."] && ![entry isEqualToString:@"Temp"]) {
        return YES;
      }
    }
  }
  for (NSString* name in @[ @"Preferences", @"Secure Preferences" ]) {
    NSString* prefPath = [profileDir stringByAppendingPathComponent:name];
    if (![fm fileExistsAtPath:prefPath]) {
      continue;
    }
    NSData* data = [NSData dataWithContentsOfFile:prefPath];
    if (!data.length) {
      return YES;  // conservative: transient I/O or empty prefs falls through to g_manager
    }
    NSError* jsonErr = nil;
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:&jsonErr];
    if (jsonErr || ![obj isKindOfClass:NSDictionary.class]) {
      return YES;
    }
    NSDictionary* extensions = obj[@"extensions"];
    NSDictionary* settings = [extensions isKindOfClass:NSDictionary.class] ? extensions[@"settings"] : nil;
    if (![settings isKindOfClass:NSDictionary.class]) {
      continue;
    }
    for (NSString* extID in settings) {
      id entry = settings[extID];
      if (![entry isKindOfClass:NSDictionary.class]) {
        continue;
      }
      // Chromium extensions::mojom::ManifestLocation: 5 = kComponent, 10 = kExternalComponent.
      id locObj = entry[@"location"];
      if (![locObj isKindOfClass:NSNumber.class]) {
        return YES;
      }
      const NSInteger loc = [locObj integerValue];
      if (loc != 5 && loc != 10) {
        return YES;
      }
    }
  }
  return NO;
}

- (void)warmUpExtensions {
  InstallExtensionSidePanelHandlers();
  [self extensionsStarted];
}

- (void)extensionsStarted {
  if (self.isShutDown || ![self accountFilesPath]) {
    return;
  }
  if (!g_manager && !ProfileMayHaveExtensions(self)) {
    Log("extensions: no installed extensions found on disk; deferring chrome://extensions management page");
    g_extensions = @[];
    g_listValid = YES;
    [self.delegate engineExtensionsDidChange:self];
    return;
  }
  __weak DewEngineCore* weakSelf = self;
  [self refreshExtensionsWithCompletion:^{
    DewEngineCore* s = weakSelf;
    [s.delegate engineExtensionsDidChange:s];
  }];
}

- (void)ensureExtensionsManagementObserver {
  if (self.isShutDown || ![self accountFilesPath]) {
    return;
  }
  NoteProfileMayHaveExtensions(self);
  if (g_manager && !g_manager.isClosed) {
    return;
  }
  __weak DewEngineCore* weakSelf = self;
  [self refreshExtensionsWithCompletion:^{
    DewEngineCore* s = weakSelf;
    [s.delegate engineExtensionsDidChange:s];
  }];
}

// MARK: Listing

- (BOOL)installedExtensionsListed {
  return g_listValid;
}

- (NSArray<DewExtensionInfo*>*)installedExtensions {
  return g_extensions;
}

- (NSString*)profileDirectory {
  return [self sharedProfilePath];
}

- (void)forgetExtensionsOfProfiles {
  DewBrowser* manager = g_manager;
  g_manager = nil;
  g_managerReady = NO;
  [manager close:YES];
  [self flushWaiters:NO];
  g_extensions = @[];
  g_manifests = nil;
  g_paths = nil;
  g_locations = nil;
  g_actionDefaultIcons = nil;
  g_incognito = nil;
  g_incognitoUpdating = NO;
  g_listValid = NO;
  [self forgetQuietInstallTabs];
  DewForgetProfileExtensionStates();
}

- (NSString*)directoryForExtension:(NSString*)identifier version:(NSString*)version path:(NSString*)prettified {
  NSFileManager* fm = NSFileManager.defaultManager;
  if (prettified.length) {
    NSString* p = prettified.stringByExpandingTildeInPath;
    if ([fm fileExistsAtPath:[p stringByAppendingPathComponent:@"manifest.json"]]) {
      return p;
    }
  }
  NSString* base = [[self.profileDirectory stringByAppendingPathComponent:@"Extensions"] stringByAppendingPathComponent:identifier];
  NSString* exact = [base stringByAppendingPathComponent:[version stringByAppendingString:@"_0"]];
  if ([fm fileExistsAtPath:[exact stringByAppendingPathComponent:@"manifest.json"]]) {
    return exact;
  }
  for (NSString* sub in [fm contentsOfDirectoryAtPath:base error:nil]) {
    NSString* d = [base stringByAppendingPathComponent:sub];
    if ([fm fileExistsAtPath:[d stringByAppendingPathComponent:@"manifest.json"]]) {
      return d;
    }
  }
  return nil;
}

static NSString* LargestIconPath(id icons) {
  if ([icons isKindOfClass:NSString.class]) {
    return icons;
  }
  if (![icons isKindOfClass:NSDictionary.class]) {
    return nil;
  }
  NSString* best = nil;
  int bestSize = -1;
  for (NSString* k in icons) {
    int size = k.intValue;
    if (size > bestSize && [icons[k] isKindOfClass:NSString.class]) {
      bestSize = size;
      best = icons[k];
    }
  }
  return best;
}

static NSDictionary* ActionDict(NSDictionary* manifest) {
  for (NSString* key in @[ @"action", @"browser_action", @"page_action" ]) {
    if ([manifest[key] isKindOfClass:NSDictionary.class]) {
      return manifest[key];
    }
  }
  return nil;
}

static NSData* ReadPNG(NSString* dir, NSString* rel) {
  if (!dir || !rel.length) {
    return nil;
  }
  NSString* path = [dir stringByAppendingPathComponent:[rel hasPrefix:@"/"] ? [rel substringFromIndex:1] : rel];
  NSData* data = [NSData dataWithContentsOfFile:path];
  if (!data) {
    return nil;
  }
  // Normalise to PNG (icons may be any image format Chrome accepts).
  NSBitmapImageRep* rep = [NSBitmapImageRep imageRepWithData:data];
  if (!rep) {
    return nil;
  }
  return [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] ?: data;
}

- (void)refreshExtensionsWithCompletion:(void (^)(void))completion {
  __weak DewEngineCore* weakSelf = self;
  [self withManagementPage:^(DewBrowser* page) {
    if (!page) {
      completion();
      return;
    }
    // developerPrivate has no disable reason for new permissions; chrome.management does ("permissions_increase").
    // `perms` are the granted permissions' messages (developerPrivate lists granted ones), `added` what an update asks
    // for beyond them: the extension's warnings (its manifest's permissions) not among the granted ones, all of them
    // when that leaves none (e.g. a granted host permission phrased differently).
    static NSString* const kScript =
        @"(async () => { const items = await chrome.developerPrivate.getExtensionsInfo({includeDisabled: true, "
         "includeTerminated: true}); const escalated = new Set(); const access = {}; try { for (const m of await "
         "chrome.management.getAll()) { if (m.disabledReason === 'permissions_increase') escalated.add(m.id); "
         "access[m.id] = {apis: m.permissions || [], hosts: m.hostPermissions || []}; } } catch (e) {} const out = []; "
         "for (const i of items.filter(i => i.type === 'EXTENSION')) { const perms = ((i.permissions && "
         "i.permissions.simplePermissions) || []).map(p => p.message); let added = null; if (escalated.has(i.id) && "
         "i.state !== 'ENABLED') { let all = []; try { all = await chrome.management.getPermissionWarningsById(i.id); } "
         "catch (e) {} added = all.filter(m => !perms.includes(m)); if (!added.length) added = all; } "
         "out.push({id: i.id, name: i.name, version: i.version, description: i.description || '', state: i.state, "
         "location: i.location, path: i.prettifiedPath || '', options: i.optionsPage ? i.optionsPage.url : '', home: "
         "(i.homePage && i.homePage.url) || '', perms, added, known: !!access[i.id], apis: (access[i.id] || {}).apis || [], hosts: "
         "(access[i.id] || {}).hosts || [], incognito: i.incognitoAccess ? (i.incognitoAccess.isEnabled "
         "? (i.incognitoAccess.isActive ? 1 : 0) : -1) : -1}); } return out; })()";
    [page evaluateJavaScript:kScript
                 userGesture:NO
                  completion:^(NSString* json, NSString* error) {
                    DewEngineCore* s = weakSelf;
                    if (!s || !json) {
                      if (error) {
                        Log("extensions: list failed: %s", error.UTF8String);
                      }
                      completion();
                      return;
                    }
                    NSArray* items = [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding]
                                                                     options:0
                                                                       error:nil];
                    g_listValid = [items isKindOfClass:NSArray.class];
                    [s applyExtensionItems:g_listValid ? items : @[]];
                    completion();
                  }];
  }];
}

// Private pages are off-the-record children of the shared profile (DewEngineCore: one OTR profile per page), where Chrome
// runs an extension only when it is allowed in incognito. The engine turns that on only for an extension the user opens
// on a private page (openHostedExtensionPopup), as Chrome's own setting would be, never for every extension: that would
// give every extension private pages unasked, and Chrome reloads an extension to apply it, which cuts off a new
// install's first run (Bitwarden never turned its inline menu on).
// Chrome reloads the extension; the script waits until it is enabled again (≤ 5 s). `changed` is NO
// when there was nothing to do (already allowed, not changeable, or loaded with --load-extension: a command-line
// extension doesn't come back from that reload, measured in E2E).
- (void)allowExtensionInIncognito:(NSString*)identifier completion:(void (^)(BOOL changed))completion {
  NSString* path = g_paths[identifier].stringByResolvingSymlinksInPath.stringByStandardizingPath;
  for (NSURL* url in self.settings.unpackedExtensions) {
    if (path.length && [url.path.stringByResolvingSymlinksInPath.stringByStandardizingPath isEqualToString:path]) {
      completion(NO);
      return;
    }
  }
  if (getenv("DEW_ENGINE_NO_INCOGNITO_EXTENSIONS") || g_incognitoUpdating || !g_incognito[identifier] ||
      g_incognito[identifier].intValue != 0) {
    completion(NO);
    return;
  }
  g_incognitoUpdating = YES;
  NSString* idJS = DewJSONStringLiteral(identifier);
  NSString* script = [NSString
      stringWithFormat:@"(async () => { const id = %@; await chrome.developerPrivate.updateExtensionConfiguration({extensionId: id, "
                        "incognitoAccess: true}); const t0 = Date.now(); let back = false; do { await new Promise(r => setTimeout(r, 100)); "
                        "const items = await chrome.developerPrivate.getExtensionsInfo({includeDisabled: true, includeTerminated: true}); "
                        "back = items.some(i => i.id === id && i.state === 'ENABLED'); } while (!back && Date.now() - t0 < 5000); "
                        "return 'reloaded in ' + (Date.now() - t0) + ' ms' + (back ? '' : ', not back'); })()",
                       idJS];
  __weak DewEngineCore* weakSelf = self;
  [self withManagementPage:^(DewBrowser* page) {
    if (!page) {
      g_incognitoUpdating = NO;
      completion(NO);
      return;
    }
    [page evaluateJavaScript:script
                 userGesture:YES
                  completion:^(NSString* json, NSString* error) {
                    g_incognitoUpdating = NO;
                    Log("extensions: %s allowed in incognito (opened on a private page): %s%s", identifier.UTF8String,
                        json.UTF8String ?: "", error ? error.UTF8String : "");
                    [weakSelf refreshExtensionsWithCompletion:^{
                      DewEngineCore* s = weakSelf;
                      [s.delegate engineExtensionsDidChange:s];
                      completion(error == nil);
                    }];
                  }];
  }];
}

- (void)applyExtensionItems:(NSArray<NSDictionary*>*)items {
  if (!g_manifests) {
    g_manifests = [NSMutableDictionary dictionary];
    g_paths = [NSMutableDictionary dictionary];
    g_locations = [NSMutableDictionary dictionary];
  }
  g_actionDefaultIcons = [NSMutableDictionary dictionary];
  NSMutableArray* list = [NSMutableArray array];
  for (NSDictionary* i in items) {
    NSString* identifier = i[@"id"];
    if (![identifier isKindOfClass:NSString.class] || !identifier.length) {
      continue;
    }
    DewExtensionInfo* info = [DewExtensionInfo new];
    info.identifier = identifier;
    info.name = i[@"name"] ?: identifier;
    info.version = i[@"version"] ?: @"";
    info.extensionDescription = i[@"description"] ?: @"";
    info.enabled = [i[@"state"] isEqualToString:@"ENABLED"];
    info.unpacked = [i[@"location"] isEqualToString:@"UNPACKED"];
    if (!g_incognito) {
      g_incognito = [NSMutableDictionary dictionary];
    }
    g_incognito[identifier] = [i[@"incognito"] isKindOfClass:NSNumber.class] ? i[@"incognito"] : @(-1);
    g_locations[identifier] = [i[@"location"] isKindOfClass:NSString.class] ? i[@"location"] : @"";
    info.permissions = [i[@"perms"] isKindOfClass:NSArray.class] ? i[@"perms"] : @[];
    info.apiPermissions = [i[@"apis"] isKindOfClass:NSArray.class] ? i[@"apis"] : @[];
    info.hostPermissions = [i[@"hosts"] isKindOfClass:NSArray.class] ? i[@"hosts"] : @[];
    // chrome.management didn't answer for it (it threw, or doesn't list it): what it reaches is unknown.
    info.permissionsKnown = [i[@"known"] isKindOfClass:NSNumber.class] && [i[@"known"] boolValue];
    if ([i[@"added"] isKindOfClass:NSArray.class]) {
      info.needsPermissionApproval = YES;
      NSMutableArray<NSString*>* added = [NSMutableArray array];
      for (id m in i[@"added"]) {
        if ([m isKindOfClass:NSString.class] && [m length]) {
          [added addObject:m];
        }
      }
      info.addedPermissions = added;
    }
    NSString* options = i[@"options"];
    info.optionsURL = options.length ? [NSURL URLWithString:options] : nil;
    NSString* home = i[@"home"];
    info.homepageURL = home.length ? [NSURL URLWithString:home] : nil;
    NSString* dir = [self directoryForExtension:identifier version:info.version path:i[@"path"]];
    NSDictionary* manifest = nil;
    if (dir) {
      NSData* data = [NSData dataWithContentsOfFile:[dir stringByAppendingPathComponent:@"manifest.json"]];
      manifest = data ? [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingFragmentsAllowed error:nil] : nil;
      g_paths[identifier] = dir;
    }
    if ([manifest isKindOfClass:NSDictionary.class]) {
      g_manifests[identifier] = manifest;
      // Its content scripts' pages reach it too (a page of its own can message them, `tabs.sendMessage`, with no
      // permission): their matches count with its host permissions.
      NSMutableArray<NSString*>* hosts = [info.hostPermissions mutableCopy];
      id scripts = manifest[@"content_scripts"];
      for (id script in [scripts isKindOfClass:NSArray.class] ? scripts : @[]) {
        id matches = [script isKindOfClass:NSDictionary.class] ? script[@"matches"] : nil;
        for (id match in [matches isKindOfClass:NSArray.class] ? matches : @[]) {
          if ([match isKindOfClass:NSString.class] && ![hosts containsObject:match]) {
            [hosts addObject:match];
          }
        }
      }
      info.hostPermissions = hosts;
      NSDictionary* action = ActionDict(manifest);
      NSString* popup = [action[@"default_popup"] isKindOfClass:NSString.class] ? action[@"default_popup"] : nil;
      info.hasPopup = popup.length > 0;
      info.popupPath = popup.length ? popup : nil;
      info.iconPNG = ReadPNG(dir, LargestIconPath(manifest[@"icons"])) ?: ReadPNG(dir, LargestIconPath(action[@"default_icon"]));
    } else {
      info.hasPopup = NO;
      // Its content scripts can't be read: what it reaches is unknown.
      info.permissionsKnown = NO;
    }
    [list addObject:info];
  }
  [list sortUsingComparator:^NSComparisonResult(DewExtensionInfo* a, DewExtensionInfo* b) {
    return [a.name localizedCaseInsensitiveCompare:b.name];
  }];
  g_extensions = list;
}

- (BOOL)sharedExtensionListValid {
  return g_listValid;
}

- (NSString*)installedDirectoryOfExtension:(NSString*)identifier {
  return g_paths[identifier];
}

- (NSString*)installLocationOfExtension:(NSString*)identifier {
  return g_locations[identifier];
}

- (DewExtensionInfo*)extensionWithIdentifier:(NSString*)identifier {
  for (DewExtensionInfo* e in g_extensions) {
    if ([e.identifier isEqualToString:identifier]) {
      return e;
    }
  }
  return nil;
}

// MARK: Enable / disable / uninstall / load unpacked

- (void)runManagement:(NSString*)script completion:(void (^)(NSString*))completion {
  [self runManagement:script acceptingPrompt:nil extension:nil completion:completion];
}

/// `promptKind`: Chrome confirms this call (patch 0032's kind: "reenable", "uninstall") and Dew already decided yes for
/// `identifier`: Chrome's question is answered (patch 0032). Without the patch Chrome's own dialog asks the person.
- (void)runManagement:(NSString*)script
      acceptingPrompt:(NSString*)promptKind
            extension:(NSString*)identifier
           completion:(void (^)(NSString*))completion {
  __weak DewEngineCore* weakSelf = self;
  const BOOL acceptDialog = promptKind != nil;
  [self withManagementPage:^(DewBrowser* page) {
    if (!page) {
      completion(@"extension management unavailable");
      return;
    }
    if (acceptDialog) {
      [page setGhostOnScreenForDialogs:YES];
      DewExpectChromeExtensionPrompt(page, promptKind, identifier, 15);
    }
    [page evaluateJavaScript:script
                 userGesture:YES
                  completion:^(NSString* json, NSString* error) {
                    if (acceptDialog) {
                      [page setGhostOnScreenForDialogs:NO];
                    }
                    [weakSelf refreshExtensionsWithCompletion:^{
                      DewEngineCore* s = weakSelf;
                      [s.delegate engineExtensionsDidChange:s];
                      completion(error);
                    }];
                  }];
  }];
}

NSString* DewJSONStringLiteral(NSString* s) {
  NSData* d = [NSJSONSerialization dataWithJSONObject:@[ s ?: @"" ] options:0 error:nil];
  NSString* a = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
  return [a substringWithRange:NSMakeRange(1, a.length - 2)];
}

static NSString* JSString(NSString* s) {
  return DewJSONStringLiteral(s);
}


- (void)setExtension:(NSString*)identifier enabled:(BOOL)enabled completion:(void (^)(NSString*))completion {
  // Enabling an extension Chrome disabled for new permissions opens Chrome's re-enable dialog, which the user never
  // answers in Dew (the management page is never on screen: the call would wait, and the dialog show the next time the
  // page's ghost is ordered in for another dialog). Only the user's answer turns it on (acceptNewPermissionsOfExtension:).
  if (enabled && [self extensionWithIdentifier:identifier].needsPermissionApproval) {
    completion(@"it needs the user's approval of new permissions");
    return;
  }
  [self runManagement:[NSString stringWithFormat:@"chrome.management.setEnabled(%@, %@).then(() => true)", JSString(identifier),
                                                 enabled ? @"true" : @"false"]
           completion:completion];
}

- (void)acceptNewPermissionsOfExtension:(NSString*)identifier completion:(void (^)(NSString*))completion {
  // chrome.management.setEnabled on an extension that escalated its permissions shows Chrome's re-enable prompt
  // (ExtensionInstallPrompt RE_ENABLE_PROMPT, "Re-enable") parented to the management page; enabling it grants them. The
  // user accepted in Dew: the page's ghost is ordered in (invisible) for Chrome to show it, and the engine presses it.
  NSString* idJS = JSString(identifier);
  double t0 = NowMs();
  void (^done)(NSString*) = [completion copy];
  __weak DewEngineCore* weakSelf = self;
  [self runManagement:[NSString stringWithFormat:@"chrome.management.setEnabled(%@, true).then(() => true)", idJS]
      acceptingPrompt:@"reenable"
            extension:identifier
           completion:^(NSString* error) {
             DewExtensionInfo* info = [weakSelf extensionWithIdentifier:identifier];
             NSString* result = error ?: (info.enabled ? nil : @"still disabled");
             Log("extensions: new permissions of %s accepted: %s (%.0f ms)", identifier.UTF8String,
                 result ? result.UTF8String : "enabled", NowMs() - t0);
             done(result);
           }];
}

- (void)uninstallExtension:(NSString*)identifier completion:(void (^)(NSString*))completion {
  // From the WebUI Chrome always confirms (ExtensionUninstallDialog); Dew already asked the user, so with patch 0032
  // Chrome's question for exactly this removal is answered yes. Without the patch Chrome's own dialog asks again, as a
  // sheet of the management page's ghost (ordered in, invisible, for it).
  NSString* idJS = JSString(identifier);
  double t0 = NowMs();
  void (^done)(NSString*) = [completion copy];
  [self runManagement:[NSString stringWithFormat:@"chrome.management.uninstall(%@, {showConfirmDialog: true}).then(() => true)", idJS]
      acceptingPrompt:@"uninstall"
            extension:identifier
           completion:^(NSString* error) {
             Log("extensions: uninstall %s from the shared profile: %s (%.0f ms)", identifier.UTF8String,
                 error ? error.UTF8String : "ok", NowMs() - t0);
             done(error);
           }];
}

NSString* const DewThemesNotSupported = @"Themes aren't supported in Dew.";

BOOL DewManifestIsPossibleTheme(NSString* manifest) {
  if (!manifest.length) {
    return NO;
  }
  id object = [NSJSONSerialization JSONObjectWithData:[manifest dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
  const BOOL read = [object isKindOfClass:NSDictionary.class];
  return dew::extprompts::IsPossibleTheme(read, read && object[@"theme"] != nil, [manifest containsString:@"\"theme\""]);
}

- (void)loadUnpackedExtensionAtPath:(NSString*)path completion:(void (^)(NSString*, NSString*))completion {
  NoteProfileMayHaveExtensions(self);
  // A theme folder would load without a word (Chrome applies it to UI Dew never shows, and Dew lists only extensions):
  // Dew adds no themes, so it isn't loaded.
  NSString* manifest = [NSString stringWithContentsOfFile:[path stringByAppendingPathComponent:@"manifest.json"]
                                                 encoding:NSUTF8StringEncoding
                                                    error:nil];
  if (DewManifestIsPossibleTheme(manifest)) {
    Log("extensions: %s is a theme; not loaded", path.lastPathComponent.UTF8String);
    completion(nil, DewThemesNotSupported);
    return;
  }
  __weak DewEngineCore* weakSelf = self;
  void (^finish)(NSString*, NSString*) = ^(NSString* identifier, NSString* error) {
    [weakSelf refreshExtensionsWithCompletion:^{
      DewEngineCore* s = weakSelf;
      [s.delegate engineExtensionsDidChange:s];
      completion(identifier, error);
    }];
  };
  // Loaded by the engine as "Load unpacked" does, with no file chooser (patch 0035).
  [self loadUnpackedAt:path
           intoProfile:DewProfileKindShared
             profileID:nil
            completion:^(DewProfileInstallStatus status, NSString* identifier, NSString* error) {
              const BOOL loaded = status == DewProfileInstallInstalled && identifier.length;
              finish(loaded ? identifier : nil, loaded ? nil : (error.length ? error : @"load failed"));
            }];
}

// MARK: Tests: a packed extension and its update

// A packed (CRX) install, as a file dropped on chrome://extensions in developer mode: the only kind besides the Web
// Store's whose updates Chrome checks for new permissions (location kInternal; unpacked ones get theirs on reload).
// Chrome's install confirmation is accepted. `identifier`: the extension listed after it and not before.
- (void)testInstallCRXAtPath:(NSString*)path completion:(void (^)(NSString* _Nullable identifier, NSString* _Nullable error))completion {
  __weak DewEngineCore* weakSelf = self;
  void (^done)(NSString*, NSString*) = [completion copy];
  [self withManagementPage:^(DewBrowser* page) {
    if (!page) {
      done(nil, @"extension management unavailable");
      return;
    }
    static NSString* const kIDs = @"(async () => { const c = await chrome.developerPrivate.getProfileConfiguration(); if "
                                   "(!c.inDeveloperMode) await chrome.developerPrivate.updateProfileConfiguration({inDeveloperMode: true}); "
                                   "return (await chrome.developerPrivate.getExtensionsInfo({includeDisabled: true})).map(i => i.id).join(','); })()";
    [page evaluateJavaScript:kIDs
                 userGesture:YES
                  completion:^(NSString* before, NSString* error) {
                    if (!before || ![page testDragFileOverPage:path]) {
                      done(nil, error ?: @"no web contents to drag the file over");
                      return;
                    }
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 300 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
                      [page setGhostOnScreenForDialogs:YES];
                      // Test only: the dropped file's id isn't known yet; yes for one install from this page (patch
                      // 0032; without it Chrome's own dialog asks).
                      DewExpectChromeExtensionPrompt(page, @"install", nil, 15);
                      NSString* js = [NSString stringWithFormat:
                          @"(async () => { await chrome.developerPrivate.notifyDragInstallInProgress(); await "
                           "chrome.developerPrivate.installDroppedFile(); const before = new Set(%@.split(',')); const t0 = Date.now(); "
                           "while (Date.now() - t0 < 15000) { await new Promise(r => setTimeout(r, 200)); const added = (await "
                           "chrome.developerPrivate.getExtensionsInfo({includeDisabled: true})).filter(i => !before.has(i.id)); if "
                           "(added.length) return added[0].id; } return ''; })()", before];
                      [page evaluateJavaScript:js
                                   userGesture:YES
                                    completion:^(NSString* json, NSString* err) {
                                      [page testEndFileDrag];
                                      [page setGhostOnScreenForDialogs:NO];
                                      NSString* identifier = json.length > 2 ? [json substringWithRange:NSMakeRange(1, json.length - 2)] : nil;
                                      Log("test: CRX %s installed as %s%s", path.lastPathComponent.UTF8String, identifier.UTF8String ?: "nothing",
                                          err ? err.UTF8String : "");
                                      [weakSelf refreshExtensionsWithCompletion:^{
                                        DewEngineCore* s = weakSelf;
                                        [s.delegate engineExtensionsDidChange:s];
                                        done(identifier.length ? identifier : nil, identifier.length ? nil : (err ?: @"not installed"));
                                      }];
                                    }];
                    });
                  }];
  }];
}

// Chrome's "Update" button in developer mode: every extension's update URL is checked now, updates install at once.
- (void)evaluateInExtensionManagement:(NSString*)script completion:(void (^)(NSString*, NSString*))completion {
  [self withManagementPage:^(DewBrowser* page) {
    if (!page) {
      completion(nil, @"extension management unavailable");
      return;
    }
    [page evaluateJavaScript:script userGesture:YES completion:completion];
  }];
}

- (void)testCheckExtensionUpdatesWithCompletion:(void (^)(NSString* _Nullable error))completion {
  [self runManagement:@"chrome.developerPrivate.autoUpdate().then(() => true)" completion:completion];
}

// MARK: Side panels (patch 0014)

- (BOOL)extensionSidePanelsSupported {
  return SidePanelPatch().options != nullptr;
}

- (DewExtensionSidePanel*)sidePanelForExtension:(NSString*)identifier tab:(DewBrowser*)tab {
  const SidePanelExports& patch = SidePanelPatch();
  if (!patch.options || !identifier.length || tab.isClosed) {
    return nil;
  }
  InstallExtensionSidePanelHandlers();
  char buffer[4096] = {0};
  int pageSpecific = 0;
  const int found = patch.options((int)tab.cefIdentifier, identifier.UTF8String, buffer, sizeof(buffer), &pageSpecific);
  if (found < 0) {
    return nil;
  }
  DewExtensionSidePanel* panel = [DewExtensionSidePanel new];
  NSURL* url = found >= 1 ? [NSURL URLWithString:@(buffer)] : nil;
  // Always one of the extension's own pages.
  if ([url.scheme isEqualToString:@"chrome-extension"] && [url.host isEqualToString:identifier]) {
    panel.url = url;
    panel.pageSpecific = pageSpecific != 0;
    panel.allowedHere = found == 1;
  }
  return panel;
}

- (BOOL)sidePanelOpensOnActionForExtension:(NSString*)identifier tab:(DewBrowser*)tab {
  const SidePanelExports& patch = SidePanelPatch();
  return patch.opensOnAction && identifier.length && !tab.isClosed &&
         patch.opensOnAction((int)tab.cefIdentifier, identifier.UTF8String) == 1;
}

- (void)extensionSidePanel:(NSString*)identifier
                       url:(NSURL*)url
                    forTab:(DewBrowser*)tab
              pageSpecific:(BOOL)pageSpecific
                   didOpen:(BOOL)opened {
  const SidePanelExports& patch = SidePanelPatch();
  if (patch.didChange && identifier.length && !tab.isClosed) {
    patch.didChange((int)tab.cefIdentifier, identifier.UTF8String, pageSpecific ? 1 : 0, url.absoluteString.UTF8String ?: "",
                    opened);
  }
}

// As a hosted popup (openHostedExtensionPopup): the page `url` in the tab's profile, its renderer's shim resolving
// "current window" to the page Chrome takes as last focused, here at each call (the panel stays while the page in front
// changes), never the panel's own window.
- (void)openHostedExtensionSidePanel:(NSString*)identifier
                                 url:(NSURL*)url
                              forTab:(DewBrowser*)tab
                          completion:(void (^)(DewBrowser* _Nullable, NSString* _Nullable))completion {
  __weak DewEngineCore* weakSelf = self;
  NSString* privateParent =
      tab.profileKind == DewProfileKindIncognito && OffTheRecordOfProfileSupported() ? OffTheRecordParentID(tab.profileIdentifier) : nil;
  void (^open)(void) = ^{
    DewEngineCore* s = weakSelf;
    DewExtensionInfo* e = [s extensionWithIdentifier:identifier];
    if (!s || !e) {
      completion(nil, @"extension not installed");
      return;
    }
    if (!e.enabled) {
      completion(nil, @"extension disabled");
      return;
    }
    if (tab.isClosed) {
      completion(nil, @"page closed");
      return;
    }
    if (![url.scheme isEqualToString:@"chrome-extension"] || ![url.host isEqualToString:identifier]) {
      completion(nil, @"not the extension's page");
      return;
    }
    // The tab's profile, as for popups: a separate-cookies workspace's copy of the extension; a private page's parent
    // profile, with the extension allowed in incognito (below).
    DewProfileKind kind = tab.profileKind == DewProfileKindIsolated || privateParent ? DewProfileKindIsolated : DewProfileKindShared;
    NSString* profileID = tab.profileKind == DewProfileKindIsolated ? tab.profileIdentifier : privateParent;
    DewBrowser* panel = [[DewBrowser alloc] initWithEngine:s
                                             profileKind:kind
                                               profileID:profileID
                                          requestContext:[s requestContextForKind:kind profileID:profileID]
                                                  active:YES
                                                internal:NO];
    panel.extensionTargetTabId = tab.cefIdentifier;
    [tab makeChromeLastActive];
    [s registerBrowser:panel];
    CefRefPtr<CefDictionaryValue> extra = [s makeExtraInfo];
    if (!extra) {
      extra = CefDictionaryValue::Create();
    }
    extra->SetInt("popupTargetTab", (int)tab.cefIdentifier);
    extra->SetInt("popupTargetWindow", 0);
    // Patch 0064 tells extensions Dew's pages are normal windows; this one isn't a page, so it stays a popup.
    extra->SetString("dew_window_type", "popup");
    extra->SetBool("popupTargetFollows", true);
    if (tab.profileKind == DewProfileKindIncognito && DewExtensionSeesPrivatePage(identifier, privateParent)) {
      extra->SetBool("popupTargetIncognito", true);
    } else if (tab.profileKind == DewProfileKindIncognito) {
      extra->SetBool("popupTargetPrivate", true);
      extra->SetString("popupTargetURL", ToStd(tab.url.absoluteString ?: @""));
      extra->SetString("popupTargetTitle", ToStd(tab.title ?: @""));
    }
    [panel createWithURL:url extraInfo:extra];
    Log("extension side panel %s for browser %ld: handle %ld", identifier.UTF8String, (long)tab.cefIdentifier,
        (long)panel.handleIdentifier);
    completion(panel, nil);
  };
  void (^start)(void) = ^{
    if (tab.profileKind != DewProfileKindIncognito) {
      open();
      return;
    }
    void (^allowed)(BOOL) = ^(BOOL changed) {
      if (changed && !tab.isClosed) {
        [tab reloadIgnoringCache:NO];
      }
      open();
    };
    if (privateParent) {
      [weakSelf allowExtensionInIncognito:identifier inIsolatedProfile:privateParent completion:allowed];
    } else {
      [weakSelf allowExtensionInIncognito:identifier completion:allowed];
    }
  };
  if ([self extensionWithIdentifier:identifier]) {
    start();
  } else {
    [self refreshExtensionsWithCompletion:start];
  }
}

// MARK: Action state / hosted popups

// Action changes reported by patch 0013, coalesced per run loop turn ("<id>\t<browser>").
static NSMutableOrderedSet<NSString*>* g_actionChanges = nil;

// Counters for `extensionActionDiagnostics` (tests).
static int g_actionWatchCalls = 0, g_actionWatchOK = 0, g_actionCallbacks = 0, g_actionDelivered = 0;

static void ExtensionActionChanged(const char* extensionID, int browserID) {
  g_actionCallbacks++;
  if (!extensionID) {
    return;
  }
  if (!g_actionChanges) {
    g_actionChanges = [NSMutableOrderedSet orderedSet];
  }
  BOOL scheduled = g_actionChanges.count > 0;
  [g_actionChanges addObject:[NSString stringWithFormat:@"%s\t%d", extensionID, browserID]];
  if (scheduled) {
    return;
  }
  dispatch_async(dispatch_get_main_queue(), ^{
    NSArray<NSString*>* changes = [g_actionChanges.array copy];  // `array` is a live view: copy before emptying the set
    [g_actionChanges removeAllObjects];
    DewEngineCore* engine = [DewEngineCore current];
    id<DewEngineDelegate> delegate = engine.delegate;
    if (!engine || engine.isShuttingDown || ![delegate respondsToSelector:@selector(engine:extensionActionDidChange:browser:)]) {
      return;
    }
    for (NSString* change in changes) {
      g_actionDelivered++;
      NSArray<NSString*>* parts = [change componentsSeparatedByString:@"\t"];
      [delegate engine:engine extensionActionDidChange:parts[0] browser:parts[1].integerValue];
    }
  });
}

namespace dew {
void WatchExtensionActions(int browserID) {
  const ExtensionActionExports& exports = ExtensionAction();
  if (!exports.watch) {
    return;
  }
  static bool registered = false;
  if (!registered) {
    registered = true;
    exports.setCallback(&ExtensionActionChanged);
  }
  g_actionWatchCalls++;
  bool ok = exports.watch(browserID);
  g_actionWatchOK += ok ? 1 : 0;
}
}  // namespace dew

// An ARGB colour from Chrome; nil when it's transparent, which is how Chrome says "not set".
static NSColor* _Nullable ColorFromARGB(uint32_t argb) {
  if ((argb >> 24) == 0) {
    return nil;
  }
  return [NSColor colorWithSRGBRed:((argb >> 16) & 0xFF) / 255.0
                             green:((argb >> 8) & 0xFF) / 255.0
                              blue:(argb & 0xFF) / 255.0
                             alpha:(argb >> 24) / 255.0];
}

- (NSString*)extensionActionDiagnostics {
  return [NSString stringWithFormat:@"watch %d (ok %d), callbacks %d, delivered %d", g_actionWatchCalls, g_actionWatchOK,
                                    g_actionCallbacks, g_actionDelivered];
}

- (BOOL)extensionActionChangesSupported {
  return ExtensionAction().state != nullptr;
}

- (DewExtensionActionState*)actionStateForExtension:(NSString*)identifier tab:(DewBrowser*)tab {
  DewExtensionInfo* info = [self extensionWithIdentifier:identifier];
  NSDictionary* manifest = g_manifests[identifier];
  NSDictionary* action = ActionDict(manifest);
  if (!info || !action) {
    return nil;
  }
  DewExtensionActionState* state = [DewExtensionActionState new];
  NSString* title = [action[@"default_title"] isKindOfClass:NSString.class] ? action[@"default_title"] : nil;
  state.title = title.length && ![title hasPrefix:@"__MSG_"] ? title : info.name;
  state.badgeText = @"";
  state.hasPopup = info.hasPopup;
  state.popupURL = info.popupPath;
  state.enabled = info.enabled;
  // Chrome's live state for this page (patch 0013): what setTitle / setIcon / setBadge* left for it, else the
  // extension's default. Read in the page's own profile (a separate-cookies workspace's copy of the extension).
  const ExtensionActionExports& exports = ExtensionAction();
  if (exports.state && tab.cefIdentifier > 0 && !tab.isClosed) {
    exports.state((int)tab.cefIdentifier, identifier.UTF8String,
                  [](void* context, const char* title, const char* badgeText, uint32_t badgeBackground,
                     uint32_t badgeTextColor, bool visible, const uint8_t* iconPNG, size_t iconPNGSize) {
                    DewExtensionActionState* s = (__bridge DewExtensionActionState*)context;
                    NSString* t = title ? @(title) : nil;
                    if (t.length) {
                      s.title = t;
                    }
                    s.badgeText = (badgeText ? @(badgeText) : nil) ?: @"";
                    s.badgeBackground = ColorFromARGB(badgeBackground);
                    s.badgeTextColor = ColorFromARGB(badgeTextColor);
                    if (iconPNG && iconPNGSize > 0) {
                      s.iconPNG = [NSData dataWithBytes:iconPNG length:iconPNGSize];
                      s.iconIsDynamic = YES;
                    }
                    (void)visible;  // Dew shows pinned buttons whatever the page; Chrome greys a hidden one
                  },
                  (__bridge void*)state);
  }
  if (!state.iconIsDynamic) {
    if (!g_actionDefaultIcons) {
      g_actionDefaultIcons = [NSMutableDictionary dictionary];
    }
    id cached = g_actionDefaultIcons[identifier];
    if (!cached) {
      NSData* iconData = ReadPNG(g_paths[identifier], LargestIconPath(action[@"default_icon"]));
      cached = iconData ?: NSNull.null;
      g_actionDefaultIcons[identifier] = cached;
    }
    state.iconPNG = (cached != NSNull.null ? (NSData*)cached : nil) ?: info.iconPNG;
  }
  return state;
}

- (void)openHostedExtensionPopup:(NSString*)identifier
                          forTab:(DewBrowser*)tab
                      completion:(void (^)(DewBrowser*, NSString*))completion {
  [self openHostedExtensionPopup:identifier forTab:tab runAction:YES completion:completion];
}

// The popup's address for `tab`: the one the action has for that page (patch 0017: action.setPopup's, else the
// manifest's), else the manifest's. Nil when Chrome says the action has no popup there.
static NSURL* _Nullable HostedPopupURL(DewExtensionInfo* e, DewBrowser* tab) {
  NSURL* manifest = nil;
  if (e.popupPath.length) {
    NSString* path = [e.popupPath hasPrefix:@"/"] ? [e.popupPath substringFromIndex:1] : e.popupPath;
    manifest = [NSURL URLWithString:[NSString stringWithFormat:@"chrome-extension://%@/%@", e.identifier, path]];
  }
  NSURL* chrome = nil;
  const ExtensionClickExports& patch = ExtensionClickPatch();
  if (patch.popupURL) {
    char buffer[4096] = {0};
    if (patch.popupURL((int)tab.cefIdentifier, e.identifier.UTF8String, buffer, sizeof(buffer))) {
      if (!buffer[0]) {
        return nil;
      }
      chrome = [NSURL URLWithString:@(buffer)];
    }
  }
  // Chrome's is always one of the extension's own pages.
  if ([chrome.scheme isEqualToString:@"chrome-extension"] && [chrome.host isEqualToString:e.identifier]) {
    return chrome;
  }
  return manifest;
}

- (void)openHostedExtensionPopup:(NSString*)identifier
                          forTab:(DewBrowser*)tab
                       runAction:(BOOL)runAction
                      completion:(void (^)(DewBrowser*, NSString*))completion {
  __weak DewEngineCore* weakSelf = self;
  // A private page of a workspace on an isolated profile is an off-the-record child of that profile (patch 0010).
  NSString* privateParent =
      tab.profileKind == DewProfileKindIncognito && OffTheRecordOfProfileSupported() ? OffTheRecordParentID(tab.profileIdentifier) : nil;
  void (^open)(void) = ^{
    DewEngineCore* s = weakSelf;
    DewExtensionInfo* e = [s extensionWithIdentifier:identifier];
    if (!s || !e) {
      completion(nil, @"extension not installed");
      return;
    }
    if (!e.enabled) {
      completion(nil, @"extension disabled");
      return;
    }
    // Ensure Chrome's last-focused normal window points to `tab` before either patch 0017's action.onClicked or a
    // hosted popup shim resolves "current window" (since tab switches defer makeChromeLastActive past commit).
    if (!tab.isClosed) {
      [tab makeChromeLastActive];
    }
    const ExtensionClickExports& patch = ExtensionClickPatch();
    if (runAction && patch.run && !tab.isClosed) {
      // A click, as Chrome's toolbar runs it (patch 0017): activeTab on the page, then the popup, or the action ran
      // without one (action.onClicked, or actions the extension was blocked from running on the page).
      const int shown = patch.run((int)tab.cefIdentifier, identifier.UTF8String);
      Log("extension action %s on browser %ld: %d", identifier.UTF8String, (long)tab.cefIdentifier, shown);
      if (shown == 0) {
        completion(nil, nil);
        return;
      }
      if (shown == 2) {
        // The action toggles the extension's side panel (sidePanel.setPanelBehavior({openPanelOnActionClick})): Chrome
        // grants nothing and opens the panel. The app toggles Dew's side panel for such a click before it gets here
        // (patch 0014, `ExtensionSidePanels.toggleOnAction`); without 0014: the popup, when the extension has one for
        // the page, as before patch 0017; else nothing.
        if (!HostedPopupURL(e, tab)) {
          completion(nil, @"the extension's action opens its side panel, which Dew doesn't have");
          return;
        }
        Log("extension action %s: side panel; its popup instead", identifier.UTF8String);
      }
    } else if (!e.hasPopup) {
      // Without patch 0017 action.onClicked needs Chrome's ExtensionActionRunner, only reachable through a toolbar
      // extensions container (CDP Extensions.triggerAction crashes without one).
      completion(nil, @"extension has no popup (action.onClicked needs Chromium patch 0017)");
      return;
    }
    NSURL* url = HostedPopupURL(e, tab);
    if (!url) {
      completion(nil, @"extension has no popup for this page");
      return;
    }
    // The popup runs in the tab's profile: a workspace with separate cookies has its own copy of the extension
    // (installed by the extension sync) with its own state and login. A private page's popup runs in its parent
    // profile (its workspace's: an isolated one, else the shared one), as Chrome runs a ("spanning") extension's pages
    // for an incognito window: the extension is allowed in incognito (just now if it wasn't, below), so its APIs see
    // the private page (the shim's "current window" is that page's window).
    DewProfileKind kind = tab.profileKind == DewProfileKindIsolated || privateParent ? DewProfileKindIsolated : DewProfileKindShared;
    NSString* profileID = tab.profileKind == DewProfileKindIsolated ? tab.profileIdentifier : privateParent;
    DewBrowser* popup = [[DewBrowser alloc] initWithEngine:s
                                             profileKind:kind
                                               profileID:profileID
                                          requestContext:[s requestContextForKind:kind profileID:profileID]
                                                  active:YES
                                                internal:NO];
    popup.extensionTargetTabId = tab.cefIdentifier;
    [s registerBrowser:popup];
    CefRefPtr<CefDictionaryValue> extra = [s makeExtraInfo];
    if (!extra) {
      extra = CefDictionaryValue::Create();
    }
    extra->SetInt("popupTargetTab", (int)tab.cefIdentifier);
    extra->SetInt("popupTargetWindow", 0);
    // Patch 0064 tells extensions Dew's pages are normal windows; this one isn't a page, so it stays a popup.
    extra->SetString("dew_window_type", "popup");
    if (tab.profileKind == DewProfileKindIncognito && DewExtensionSeesPrivatePage(identifier, privateParent)) {
      // The extension sees the private page (patch 0052): the shim resolves it through Chrome's APIs, as any page.
      extra->SetBool("popupTargetIncognito", true);
    } else if (tab.profileKind == DewProfileKindIncognito) {
      // Without patch 0052 Chrome's tabs / windows APIs don't show extensions a private page (a non-primary OTR
      // profile): the popup's shim stands in for it with its URL and title.
      extra->SetBool("popupTargetPrivate", true);
      extra->SetString("popupTargetURL", ToStd(tab.url.absoluteString ?: @""));
      extra->SetString("popupTargetTitle", ToStd(tab.title ?: @""));
    }
    [popup createWithURL:url extraInfo:extra];
    [popup enableAutoResizeMin:NSMakeSize(25, 25) max:NSMakeSize(800, 600)];
    completion(popup, nil);
  };
  // Opened on a private page: the user wants the extension there. Allow it in incognito (Chrome reloads it) and load
  // the page again, as Chrome injects an extension's content scripts only into pages loaded after it is allowed.
  void (^start)(void) = ^{
    if (tab.profileKind != DewProfileKindIncognito) {
      open();
      return;
    }
    void (^allowed)(BOOL) = ^(BOOL changed) {
      if (changed && !tab.isClosed) {
        [tab reloadIgnoringCache:NO];
      }
      open();
    };
    if (privateParent) {
      [weakSelf allowExtensionInIncognito:identifier inIsolatedProfile:privateParent completion:allowed];
    } else {
      [weakSelf allowExtensionInIncognito:identifier completion:allowed];
    }
  };
  if ([self extensionWithIdentifier:identifier]) {
    start();
  } else {
    [self refreshExtensionsWithCompletion:start];
  }
}

@end

namespace dew {

namespace {

// chrome.action.openPopup() (patch 0017): Chrome asks for the extension's popup over the page in front of the window it
// takes as current; the app decides and shows it as it shows one for a click, without running the action.
// Chrome's popup URL for its page is left aside: the popup is the one the action has for the page Dew shows it over
// (the target page when a popup asked), read when it opens.
bool OnExtensionPopupRequest(int requestID, int browserID, const char* extensionID, const char* /*popupURL*/) {
  DewEngineCore* engine = [DewEngineCore current];
  DewBrowser* tab = [engine browserForCefIdentifier:browserID];
  // A popup asking for its extension's popup again: the page it is for.
  if (tab.extensionTargetTabId) {
    tab = [engine browserForCefIdentifier:(int)tab.extensionTargetTabId];
  }
  NSString* identifier = extensionID ? @(extensionID) : nil;
  id<DewEngineDelegate> delegate = engine.delegate;
  if (!tab || tab.isInternal || tab.isClosed || !identifier.length ||
      ![delegate respondsToSelector:@selector(engine:extensionPopupRequest:forTab:open:)]) {
    Log("extension popup request %d (%s) on browser %d: no page", requestID, extensionID ?: "", browserID);
    return false;
  }
  __block BOOL opened = NO;
  __weak DewEngineCore* weakEngine = engine;
  __weak DewBrowser* weakTab = tab;
  BOOL accepted = [delegate engine:engine
             extensionPopupRequest:identifier
                            forTab:tab
                              open:^(void (^completion)(DewBrowser* _Nullable, NSString* _Nullable)) {
                                if (opened) {
                                  completion(nil, @"already opened");
                                  return;
                                }
                                opened = YES;
                                // Never inside Chrome's call that asked: it answers once the popup is there.
                                dispatch_async(dispatch_get_main_queue(), ^{
                                  DewEngineCore* e = weakEngine;
                                  DewBrowser* t = weakTab;
                                  if (!e || !t || t.isClosed) {
                                    ExtensionClickPatch().popupShown(requestID, false);
                                    completion(nil, @"page closed");
                                    return;
                                  }
                                  [e openHostedExtensionPopup:identifier
                                                       forTab:t
                                                    runAction:NO
                                                   completion:^(DewBrowser* popup, NSString* error) {
                                                     ExtensionClickPatch().popupShown(requestID, popup != nil);
                                                     completion(popup, error);
                                                   }];
                                });
                              }];
  Log("extension popup request %d (%s) on browser %d: %s", requestID, extensionID, browserID,
      accepted ? "accepted" : "refused");
  if (accepted) {
    // The extension's call waits for the popup: if the app never opens it (its window or account went meanwhile),
    // it fails after 10 s, as Chrome's browserAction.openPopup() gives up waiting for its popup.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      if (!opened) {
        opened = YES;
        Log("extension popup request %d: not opened within 10 s", requestID);
        ExtensionClickPatch().popupShown(requestID, false);
      }
    });
  }
  return accepted;
}

}  // namespace

void InstallExtensionPopupHandler() {
  if (ExtensionClickPatch().setPopupHandler) {
    ExtensionClickPatch().setPopupHandler(&OnExtensionPopupRequest);
  } else {
    Log("extension actions: no patch 0017 exports; chrome.action.openPopup() and popup-less actions don't work");
  }
}

bool ExtensionsSeePrivatePages() {
  static const bool sees = [] {
    void* image = FrameworkImage();
    const bool found = image && dew::EngineExport(image, "extension_private_pages_v1");
    Log("extensions: %s", found ? "allowed in incognito, they see private pages (patch 0052)"
                                : "private pages are hidden from Chrome's tabs and windows APIs (no patch 0052)");
    return found;
  }();
  return sees;
}

}  // namespace dew
