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

using namespace dew;

static NSArray<DewExtensionInfo*>* g_extensions = @[];
static NSMutableDictionary<NSString*, NSDictionary*>* g_manifests = nil;  // id -> manifest
static NSMutableDictionary<NSString*, NSString*>* g_paths = nil;          // id -> directory
static NSMutableDictionary<NSString*, NSString*>* g_locations = nil;      // id -> developerPrivate location
static BOOL g_listValid = NO;                                             // last listing succeeded
static DewBrowser* g_manager = nil;
static BOOL g_managerReady = NO;
// Alloy-style chrome://extensions lacks chrome.developerPrivate (measured on CEF 154), so internal browsers are
// Chrome style unless DEW_ENGINE_MANAGER_ALLOY=1 (then falls back after ~4.5 s if the APIs are missing).
BOOL DewInternalBrowsersUseAlloy = NO;
static NSMutableArray<void (^)(BOOL)>* g_waiters = nil;
// Installed extensions whose "Allow in Incognito" the engine turned on (or tried to): tried once per install.
static NSMutableSet<NSString*>* g_incognitoRequested = nil;
static BOOL g_incognitoUpdating = NO;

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

- (void)startManagementPage {
  g_managerReady = NO;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    DewInternalBrowsersUseAlloy = getenv("DEW_ENGINE_MANAGER_ALLOY") != nullptr;
  });
  g_manager = [[DewBrowser alloc] initWithEngine:self
                                    profileKind:DewProfileKindShared
                                      profileID:nil
                                 requestContext:[self requestContextForKind:DewProfileKindShared profileID:nil]
                                backgroundColor:NSColor.whiteColor
                                         active:NO
                                       internal:YES];
  [self registerBrowser:g_manager];
  [g_manager createWithURL:[NSURL URLWithString:@"chrome://extensions/"] extraInfo:nullptr];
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
                         [s installManagementObserver];
                         [s flushWaiters:YES];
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

- (void)installManagementObserver {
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
  [g_manager executeDevToolsMethod:@"Runtime.enable"
                        paramsJSON:nil
                        completion:^(NSString*, NSString*) {
                          [g_manager executeDevToolsMethod:@"Runtime.addBinding"
                                                paramsJSON:@"{\"name\":\"__dewExtChanged\"}"
                                                completion:^(NSString*, NSString*) {
                                                  [g_manager
                                                      evaluateJavaScript:@"chrome.developerPrivate.onItemStateChanged.addListener("
                                                                          "e => __dewExtChanged(JSON.stringify({id: e.item_id, "
                                                                          "type: e.event_type}))); true"
                                                             userGesture:NO
                                                              completion:^(NSString*, NSString*){
                                                              }];
                                                }];
                        }];
}

- (void)warmUpExtensions {
  [self extensionsStarted];
}

- (void)extensionsStarted {
  __weak DewEngineCore* weakSelf = self;
  [self refreshExtensionsWithCompletion:^{
    DewEngineCore* s = weakSelf;
    [s.delegate engineExtensionsDidChange:s];
  }];
}

// MARK: Listing

- (NSArray<DewExtensionInfo*>*)installedExtensions {
  return g_extensions;
}

- (NSString*)profileDirectory {
  char resolved[PATH_MAX];
  NSString* root = realpath(self.userDataDirectory.fileSystemRepresentation, resolved) ? [NSString stringWithUTF8String:resolved]
                                                                                       : self.userDataDirectory.path;
  return [root stringByAppendingPathComponent:@"Default"];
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
    static NSString* const kScript =
        @"(async () => { const items = await chrome.developerPrivate.getExtensionsInfo({includeDisabled: true, "
         "includeTerminated: true}); return items.filter(i => i.type === 'EXTENSION').map(i => ({id: i.id, name: i.name, "
         "version: i.version, description: i.description || '', state: i.state, location: i.location, "
         "path: i.prettifiedPath || '', options: i.optionsPage ? i.optionsPage.url : '', home: (i.homePage && "
         "i.homePage.url) || '', perms: ((i.permissions && i.permissions.simplePermissions) || []).map(p => p.message), "
         "incognito: i.incognitoAccess ? (i.incognitoAccess.isEnabled ? (i.incognitoAccess.isActive ? 1 : 0) : -1) : -1})); })()";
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
                    // Newly installed (or never allowed) extensions: allowed in incognito first, and listed again once
                    // Chrome reloaded them, so callers see the extension as it will run.
                    if (g_listValid && [s allowInIncognito:items then:^{
                          [weakSelf refreshExtensionsWithCompletion:completion];
                        }]) {
                      return;
                    }
                    completion();
                  }];
  }];
}

// Every extension runs in every page, private ones included. Private pages are off-the-record children
// of the shared profile (DewEngineCore: one OTR profile per page), where Chrome runs an extension only when it is allowed
// in incognito: the engine turns "Allow in Incognito" on for every installed extension that can have it (existing
// installs and new ones), through the same management page as enable / disable (developerPrivate). Chrome reloads an
// enabled extension when the setting changes: once per extension, ever (the setting persists in the profile); the
// script waits until the reloaded extensions are enabled again (≤ 5 s). Returns NO when there was nothing to do.
- (BOOL)allowInIncognito:(NSArray<NSDictionary*>*)items then:(void (^)(void))then {
  if (getenv("DEW_ENGINE_NO_INCOGNITO_EXTENSIONS") || g_incognitoUpdating) {
    return NO;
  }
  if (!g_incognitoRequested) {
    g_incognitoRequested = [NSMutableSet set];
  }
  // Tried once per install: an extension uninstalled and installed again (a new install: not allowed) is tried again.
  NSMutableSet<NSString*>* installed = [NSMutableSet set];
  for (NSDictionary* i in items) {
    if ([i[@"id"] isKindOfClass:NSString.class]) {
      [installed addObject:i[@"id"]];
    }
  }
  [g_incognitoRequested intersectSet:installed];
  // Extensions loaded with --load-extension (developer / test launches) are left alone: Chrome reloads an extension to
  // apply the setting, and a command-line one doesn't come back from that (measured: "not back" after 5 s, E2E).
  NSMutableSet<NSString*>* commandLine = [NSMutableSet set];
  for (NSURL* url in self.settings.unpackedExtensions) {
    [commandLine addObject:url.path.stringByResolvingSymlinksInPath.stringByStandardizingPath];
  }
  NSMutableArray<NSString*>* ids = [NSMutableArray array];
  NSMutableArray<NSString*>* enabled = [NSMutableArray array];
  for (NSDictionary* i in items) {
    NSString* identifier = [i[@"id"] isKindOfClass:NSString.class] ? i[@"id"] : nil;
    NSString* path = [i[@"path"] isKindOfClass:NSString.class] ? i[@"path"] : @"";
    if (path.length && [commandLine containsObject:path.stringByExpandingTildeInPath.stringByResolvingSymlinksInPath.stringByStandardizingPath]) {
      continue;
    }
    if (identifier.length && [i[@"incognito"] isKindOfClass:NSNumber.class] && [i[@"incognito"] intValue] == 0 &&
        ![g_incognitoRequested containsObject:identifier]) {
      [ids addObject:DewJSONStringLiteral(identifier)];
      if ([i[@"state"] isEqualToString:@"ENABLED"]) {
        [enabled addObject:DewJSONStringLiteral(identifier)];
      }
      [g_incognitoRequested addObject:identifier];
    }
  }
  if (!ids.count) {
    return NO;
  }
  g_incognitoUpdating = YES;
  NSString* script = [NSString
      stringWithFormat:@"(async () => { const ids = [%@], enabled = [%@], out = []; for (const id of ids) { try { await "
                        "chrome.developerPrivate.updateExtensionConfiguration({extensionId: id, incognitoAccess: true}); out.push(id + ':ok'); } "
                        "catch (e) { out.push(id + ':' + ((e && e.message) || e)); } } const t0 = Date.now(); let left = enabled; "
                        "do { await new Promise(r => setTimeout(r, 100)); const items = await chrome.developerPrivate.getExtensionsInfo("
                        "{includeDisabled: true, includeTerminated: true}); left = enabled.filter(id => !items.some(i => i.id === id && "
                        "i.state === 'ENABLED')); } while (left.length && Date.now() - t0 < 5000); out.push('reloaded in ' + (Date.now() - t0) + ' ms' + "
                        "(left.length ? ', not back: ' + left.join(',') : '')); return out.join(' '); })()",
                       [ids componentsJoinedByString:@","], [enabled componentsJoinedByString:@","]];
  void (^next)(void) = [then copy];
  [self withManagementPage:^(DewBrowser* page) {
    if (!page) {
      g_incognitoUpdating = NO;
      next();
      return;
    }
    [page evaluateJavaScript:script
                 userGesture:YES
                  completion:^(NSString* json, NSString* error) {
                    g_incognitoUpdating = NO;
                    Log("extensions: allowed in incognito: %s%s", json.UTF8String ?: "", error ? error.UTF8String : "");
                    next();
                  }];
  }];
  return YES;
}

- (void)applyExtensionItems:(NSArray<NSDictionary*>*)items {
  if (!g_manifests) {
    g_manifests = [NSMutableDictionary dictionary];
    g_paths = [NSMutableDictionary dictionary];
    g_locations = [NSMutableDictionary dictionary];
  }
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
    g_locations[identifier] = [i[@"location"] isKindOfClass:NSString.class] ? i[@"location"] : @"";
    info.permissions = [i[@"perms"] isKindOfClass:NSArray.class] ? i[@"perms"] : @[];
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
      NSDictionary* action = ActionDict(manifest);
      NSString* popup = [action[@"default_popup"] isKindOfClass:NSString.class] ? action[@"default_popup"] : nil;
      info.hasPopup = popup.length > 0;
      info.popupPath = popup.length ? popup : nil;
      info.iconPNG = ReadPNG(dir, LargestIconPath(manifest[@"icons"])) ?: ReadPNG(dir, LargestIconPath(action[@"default_icon"]));
    } else {
      info.hasPopup = NO;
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
  [self runManagement:script acceptDialog:NO completion:completion];
}

- (void)runManagement:(NSString*)script acceptDialog:(BOOL)acceptDialog completion:(void (^)(NSString*))completion {
  __weak DewEngineCore* weakSelf = self;
  [self withManagementPage:^(DewBrowser* page) {
    if (!page) {
      completion(@"extension management unavailable");
      return;
    }
    if (acceptDialog) {
      [page setGhostOnScreenForDialogs:YES];
      [page acceptChromeDialogWithin:10];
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

NSString* DewLoadUnpackedScript(NSString* path) {
  return [NSString
      stringWithFormat:@"(async () => { const before = new Set((await chrome.developerPrivate.getExtensionsInfo({includeDisabled: "
                        "true})).map(i => i.id)); let err = null; try { const cfg = await chrome.developerPrivate.getProfileConfiguration(); "
                        "if (!cfg.inDeveloperMode) await chrome.developerPrivate.updateProfileConfiguration({inDeveloperMode: true}); "
                        "await chrome.developerPrivate.loadUnpacked({failQuietly: "
                        "true, populateError: true}); } catch (e) { err = String(e); } const after = await "
                        "chrome.developerPrivate.getExtensionsInfo({includeDisabled: true}); const target = %@; const added = "
                        "after.filter(i => !before.has(i.id)).map(i => i.id); const byPath = after.filter(i => i.prettifiedPath && "
                        "(i.prettifiedPath === target || target.endsWith(i.prettifiedPath.replace(/^~/, '')))).map(i => i.id); "
                        "return JSON.stringify({id: added[0] || byPath[0] || null, err}); })()",
                       JSString(path)];
}

- (void)setExtension:(NSString*)identifier enabled:(BOOL)enabled completion:(void (^)(NSString*))completion {
  [self runManagement:[NSString stringWithFormat:@"chrome.management.setEnabled(%@, %@).then(() => true)", JSString(identifier),
                                                 enabled ? @"true" : @"false"]
           completion:completion];
}

- (void)uninstallExtension:(NSString*)identifier completion:(void (^)(NSString*))completion {
  // From the WebUI Chrome always confirms (ExtensionUninstallDialog); Dew already asked the user, so the
  // engine shows the management page's ghost (invisible) for Chrome to parent the dialog and accepts it.
  NSString* idJS = JSString(identifier);
  [self runManagement:[NSString stringWithFormat:@"chrome.management.uninstall(%@, {showConfirmDialog: true}).then(() => true)", idJS]
         acceptDialog:YES
           completion:completion];
}

- (void)loadUnpackedExtensionAtPath:(NSString*)path completion:(void (^)(NSString*, NSString*))completion {
  __weak DewEngineCore* weakSelf = self;
  void (^finish)(NSString*, NSString*) = ^(NSString* identifier, NSString* error) {
    [weakSelf refreshExtensionsWithCompletion:^{
      DewEngineCore* s = weakSelf;
      [s.delegate engineExtensionsDidChange:s];
      completion(identifier, error);
    }];
  };
  // chrome.developerPrivate.loadUnpacked() asks for the directory with a file chooser; the management page is
  // internal, so the engine answers that chooser with `path` (never shown to the user).
  [self withManagementPage:^(DewBrowser* page) {
    if (!page) {
      finish(nil, @"extension management unavailable");
      return;
    }
    [page setPendingFileChooserPath:path];
    NSString* script = DewLoadUnpackedScript(path);
    [page evaluateJavaScript:script
                 userGesture:YES
                  completion:^(NSString* json, NSString* error) {
                    NSString* inner = nil;
                    if (json.length > 2) {
                      inner = [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding]
                                                              options:NSJSONReadingFragmentsAllowed
                                                                error:nil];
                    }
                    NSDictionary* d = inner ? [NSJSONSerialization JSONObjectWithData:[inner dataUsingEncoding:NSUTF8StringEncoding]
                                                                               options:0
                                                                                 error:nil]
                                            : nil;
                    NSString* identifier = [d[@"id"] isKindOfClass:NSString.class] ? d[@"id"] : nil;
                    NSString* err = [d[@"err"] isKindOfClass:NSString.class] ? d[@"err"] : nil;
                    finish(identifier, identifier ? nil : (err ?: error ?: @"load failed"));
                  }];
  }];
}

// MARK: Action state / hosted popups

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
  state.iconPNG = ReadPNG(g_paths[identifier], LargestIconPath(action[@"default_icon"])) ?: info.iconPNG;
  state.badgeText = @"";
  state.hasPopup = info.hasPopup;
  state.popupURL = info.popupPath;
  state.enabled = info.enabled;
  NSDictionary* overrides = [tab extensionActionOverrides][identifier];
  if ([overrides[@"title"] isKindOfClass:NSString.class]) {
    state.title = overrides[@"title"];
  }
  if ([overrides[@"badge"] isKindOfClass:NSString.class]) {
    state.badgeText = overrides[@"badge"];
  }
  return state;
}

- (void)openHostedExtensionPopup:(NSString*)identifier
                          forTab:(DewBrowser*)tab
                      completion:(void (^)(DewBrowser*, NSString*))completion {
  __weak DewEngineCore* weakSelf = self;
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
    if (!e.hasPopup) {
      // action.onClicked needs Chrome's ExtensionActionRunner, only reachable through a toolbar extensions
      // container (CDP Extensions.triggerAction crashes without one).
      completion(nil, @"extension has no popup (action.onClicked is not supported in hosted mode)");
      return;
    }
    NSString* path = [e.popupPath hasPrefix:@"/"] ? [e.popupPath substringFromIndex:1] : e.popupPath;
    NSURL* url = [NSURL URLWithString:[NSString stringWithFormat:@"chrome-extension://%@/%@", identifier, path]];
    // The popup runs in the tab's profile: a workspace with separate cookies has its own copy of the extension
    // (installed by the extension sync) with its own state and login. A private page's popup runs in the shared
    // profile, as Chrome runs a ("spanning") extension's pages for an incognito window: the extension is allowed in
    // incognito, so its APIs see the private page (the shim's "current window" is that page's window).
    DewProfileKind kind = tab.profileKind == DewProfileKindIsolated ? DewProfileKindIsolated : DewProfileKindShared;
    NSString* profileID = kind == DewProfileKindIsolated ? tab.profileIdentifier : nil;
    DewBrowser* popup = [[DewBrowser alloc] initWithEngine:s
                                             profileKind:kind
                                               profileID:profileID
                                          requestContext:[s requestContextForKind:kind profileID:profileID]
                                         backgroundColor:NSColor.whiteColor
                                                  active:YES
                                                internal:NO];
    popup.extensionTargetTabId = tab.cefIdentifier;
    // The popup's shim resolves "current window" to Chrome's last-focused normal window: make it the target's.
    [tab makeChromeLastActive];
    [s registerBrowser:popup];
    CefRefPtr<CefDictionaryValue> extra = [s makeExtraInfo];
    if (!extra) {
      extra = CefDictionaryValue::Create();
    }
    extra->SetInt("popupTargetTab", (int)tab.cefIdentifier);
    extra->SetInt("popupTargetWindow", 0);
    if (tab.profileKind == DewProfileKindIncognito) {
      // Chrome's tabs / windows APIs don't show extensions a private page (a non-primary OTR profile): the
      // popup's shim stands in for it with its URL and title.
      extra->SetBool("popupTargetPrivate", true);
      extra->SetString("popupTargetURL", ToStd(tab.url.absoluteString ?: @""));
      extra->SetString("popupTargetTitle", ToStd(tab.title ?: @""));
    }
    [popup createWithURL:url extraInfo:extra];
    [popup enableAutoResizeMin:NSMakeSize(25, 25) max:NSMakeSize(800, 600)];
    completion(popup, nil);
  };
  if ([self extensionWithIdentifier:identifier]) {
    open();
  } else {
    [self refreshExtensionsWithCompletion:open];
  }
}

@end
