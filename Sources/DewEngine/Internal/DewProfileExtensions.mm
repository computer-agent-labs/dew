// Extensions in isolated profiles (workspaces with "separate cookies").
//
// Every isolated profile is its own Chrome profile with its own extension system. The shared profile is the source
// (Dew installs, lists and scopes extensions there); the app tells the engine which of them a workspace should
// have active, and the engine makes that workspace's profile match:
//  - Web Store extensions: a real Web Store install in that profile. An internal page on chromewebstore.google.com
//    in the profile calls webstorePrivate.beginInstallWithManifest3 with the manifest of the shared profile's copy
//    (Chrome's "loose" check only rejects new permissions, so an older manifest still matches the current CRX) and
//    completeInstall. The store hook (DewEngineCore kWebStoreInterceptScript) auto-approves on that internal page and
//    Chrome's install dialog is accepted like for user installs. The copy updates from the store on its own.
//  - Unpacked extensions: developerPrivate.loadUnpacked with the same directory (file chooser answered).
//  - Enable state: active in the workspace (global ∪ workspace scope) → enabled, the other shared ones disabled.
//  - Extensions the shared profile no longer has are uninstalled (only when the shared list is known).
// Extension data (logins, settings, storage) stays per profile by design: e.g. a password manager signs in once per
// separate-cookies workspace.
// Chrome dialogs (install / uninstall confirmation) are one at a time: syncs and mirror installs run as serialized
// jobs, and each dialog operation waits for user-initiated dialog acceptances to finish.
#import "DewInternal.h"

using namespace dew;

@interface DewProfileExtState : NSObject
@property(nonatomic, strong, nullable) DewBrowser* manager;
@property(nonatomic) BOOL managerReady;
@property(nonatomic, strong) NSMutableArray* managerWaiters;
@property(nonatomic, strong, nullable) DewBrowser* store;
@property(nonatomic) BOOL storeReady;
@property(nonatomic, strong) NSMutableArray* storeWaiters;
@property(nonatomic) double quietUntilMs;
@end

@implementation DewProfileExtState
- (instancetype)init {
  if ((self = [super init])) {
    _managerWaiters = [NSMutableArray array];
    _storeWaiters = [NSMutableArray array];
  }
  return self;
}
@end

static NSMutableDictionary<NSString*, DewProfileExtState*>* g_profileStates;  // "iso:<id>" / "shared" -> state
static NSMutableArray* g_jobs;
static BOOL g_jobRunning = NO;
// Bumped by an account switch: a job of the last account's profiles that ends later doesn't start the next one twice.
static NSInteger g_jobGeneration = 0;

static NSString* const kManagerReadyJS = @"typeof chrome !== 'undefined' && !!chrome.developerPrivate && !!chrome.management";
static NSString* const kStoreReadyJS =
    @"document.readyState !== 'loading' && !!(window.chrome && chrome.webstorePrivate && "
     "chrome.webstorePrivate.beginInstallWithManifest3 && chrome.webstorePrivate.beginInstallWithManifest3.__dew)";
// `escalated`: Chrome disabled the copy for new permissions (an update from the store, as in the shared profile).
static NSString* const kListJS =
    @"(async () => { const escalated = new Set(); try { for (const m of await chrome.management.getAll()) if "
     "(m.disabledReason === 'permissions_increase') escalated.add(m.id); } catch (e) {} return JSON.stringify((await "
     "chrome.developerPrivate.getExtensionsInfo({includeDisabled: true, includeTerminated: true})).filter(i => i.type === "
     "'EXTENSION').map(i => ({id: i.id, name: i.name, version: i.version, state: i.state, location: i.location, escalated: "
     "escalated.has(i.id) && i.state !== 'ENABLED'}))); })()";

static NSString* StateKey(DewProfileKind kind, NSString* profileID) {
  return kind == DewProfileKindIsolated ? [@"iso:" stringByAppendingString:profileID ?: @"default"] : @"shared";
}

static DewProfileExtState* StateFor(DewProfileKind kind, NSString* profileID) {
  if (!g_profileStates) {
    g_profileStates = [NSMutableDictionary dictionary];
  }
  NSString* key = StateKey(kind, profileID);
  DewProfileExtState* st = g_profileStates[key];
  if (!st) {
    st = [DewProfileExtState new];
    g_profileStates[key] = st;
  }
  return st;
}

// MARK: Serialized jobs

static void RunNextJob(void) {
  if (g_jobRunning || !g_jobs.count) {
    return;
  }
  g_jobRunning = YES;
  void (^job)(void (^)(void)) = g_jobs.firstObject;
  [g_jobs removeObjectAtIndex:0];
  const NSInteger generation = g_jobGeneration;
  job(^{
    if (generation != g_jobGeneration) {
      return;
    }
    g_jobRunning = NO;
    dispatch_async(dispatch_get_main_queue(), ^{
      RunNextJob();
    });
  });
}

static void EnqueueJob(void (^job)(void (^done)(void))) {
  if (!g_jobs) {
    g_jobs = [NSMutableArray array];
  }
  [g_jobs addObject:[job copy]];
  RunNextJob();
}

// Installs into the shared profile (`installWebStoreExtensionInSharedProfile:`) not finished yet: each one's failure, called
// when the account's profile closes under it (its job dropped, or cut off mid-way), so its caller doesn't wait forever.
static NSMutableDictionary<NSNumber*, void (^)(void)>* g_pendingInstallFailures;
static NSInteger g_nextPendingInstall;

void DewForgetProfileExtensionStates(void) {
  g_jobGeneration++;
  g_jobs = nil;
  g_jobRunning = NO;
  g_profileStates = nil;  // their management and store pages close with every other browser
  NSArray<void (^)(void)>* failures = g_pendingInstallFailures.allValues;
  g_pendingInstallFailures = nil;
  for (void (^fail)(void) in failures) {
    dispatch_async(dispatch_get_main_queue(), fail);
  }
}

/// Runs `block` once no Chrome dialog acceptance is in progress (user installs / uninstalls), at most after 30 s.
static void WhenNoDialog(void (^block)(void), int attempt = 0) {
  if (DewActiveDialogAcceptors <= 0 || attempt > 150) {
    block();
    return;
  }
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 200 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
    WhenNoDialog(block, attempt + 1);
  });
}

/// evaluateJavaScript with the JSON result decoded (string, number, bool, array, dictionary).
static void Eval(DewBrowser* page, NSString* script, BOOL gesture, void (^completion)(id _Nullable value, NSString* _Nullable error)) {
  [page evaluateJavaScript:script
               userGesture:gesture
                completion:^(NSString* json, NSString* error) {
                  id value = json ? [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding]
                                                                    options:NSJSONReadingFragmentsAllowed
                                                                      error:nil]
                                  : nil;
                  completion(value, error);
                }];
}

static void PollReady(DewBrowser* page, NSString* js, int attempt, int maxAttempts, void (^done)(BOOL ok)) {
  if (!page || page.isClosed) {
    done(NO);
    return;
  }
  Eval(page, js, NO, ^(id value, NSString*) {
    if ([value isKindOfClass:NSNumber.class] && [value boolValue]) {
      done(YES);
      return;
    }
    if (attempt >= maxAttempts) {
      done(NO);
      return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 200 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
      PollReady(page, js, attempt + 1, maxAttempts, done);
    });
  });
}

static void RunOps(NSArray<void (^)(void (^)(void))>* ops, NSUInteger index, void (^finish)(void)) {
  if (index >= ops.count) {
    finish();
    return;
  }
  void (^op)(void (^)(void)) = ops[index];
  op(^{
    dispatch_async(dispatch_get_main_queue(), ^{
      RunOps(ops, index + 1, finish);
    });
  });
}

static NSArray<NSDictionary*>* ParseList(id value) {
  if (![value isKindOfClass:NSString.class]) {
    return nil;
  }
  id items = [NSJSONSerialization JSONObjectWithData:[value dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
  return [items isKindOfClass:NSArray.class] ? items : nil;
}

@implementation DewEngineCore (ProfileExtensions)

// MARK: Internal pages of a profile

- (DewBrowser*)newInternalPageForKind:(DewProfileKind)kind profileID:(NSString*)profileID {
  DewBrowser* page = [[DewBrowser alloc] initWithEngine:self
                                          profileKind:kind
                                            profileID:profileID
                                       requestContext:[self requestContextForKind:kind profileID:profileID]
                                      backgroundColor:NSColor.whiteColor
                                               active:NO
                                             internal:YES];
  [self registerBrowser:page];
  return page;
}

/// chrome://extensions of an isolated profile (developerPrivate / management), created on demand.
- (void)withIsolatedManager:(NSString*)profileID block:(void (^)(DewBrowser* _Nullable page))block {
  if (self.isQuitting || self.isShutDown) {
    block(nil);
    return;
  }
  DewProfileExtState* st = StateFor(DewProfileKindIsolated, profileID);
  if (st.manager && st.managerReady && !st.manager.isClosed) {
    block(st.manager);
    return;
  }
  [st.managerWaiters addObject:[block copy]];
  if (st.manager && !st.manager.isClosed) {
    return;  // starting
  }
  st.managerReady = NO;
  st.manager = [self newInternalPageForKind:DewProfileKindIsolated profileID:profileID];
  DewBrowser* page = st.manager;
  [self whenProfileReady:DewProfileKindIsolated
               profileID:profileID
                     run:^{
                       if (!page.isClosed) {
                         [page createWithURL:[NSURL URLWithString:@"chrome://extensions/"] extraInfo:nullptr];
                       }
                     }];
  PollReady(page, kManagerReadyJS, 0, 120, ^(BOOL ok) {
    if (st.manager != page) {
      return;
    }
    st.managerReady = ok;
    if (!ok) {
      Log("extensions: chrome://extensions of isolated profile %s not ready", profileID.UTF8String);
    }
    NSArray* waiters = [st.managerWaiters copy];
    [st.managerWaiters removeAllObjects];
    for (void (^w)(DewBrowser*) in waiters) {
      w(ok ? page : nil);
    }
  });
}

/// An internal Chrome Web Store page (store hook in auto-approve mode) in the given profile, created on demand.
- (void)withStorePageForKind:(DewProfileKind)kind
                   profileID:(NSString*)profileID
                   extension:(NSString*)identifier
                       block:(void (^)(DewBrowser* _Nullable page))block {
  if (self.isQuitting || self.isShutDown) {
    block(nil);
    return;
  }
  DewProfileExtState* st = StateFor(kind, profileID);
  if (st.store && st.storeReady && !st.store.isClosed) {
    block(st.store);
    return;
  }
  [st.storeWaiters addObject:[block copy]];
  if (st.store && !st.store.isClosed) {
    return;
  }
  st.storeReady = NO;
  st.store = [self newInternalPageForKind:kind profileID:profileID];
  st.store.autoApproveStoreInstalls = YES;
  NSURL* url = [NSURL URLWithString:[@"https://chromewebstore.google.com/detail/" stringByAppendingString:identifier]];
  DewBrowser* page = st.store;
  __weak DewEngineCore* weakSelf = self;
  [self whenProfileReady:kind
               profileID:profileID
                     run:^{
                       if (!page.isClosed) {
                         [page createWithURL:url extraInfo:[weakSelf makeExtraInfo]];
                       }
                     }];
  PollReady(page, kStoreReadyJS, 0, 200, ^(BOOL ok) {
    if (st.store != page) {
      return;
    }
    st.storeReady = ok;
    if (!ok) {
      Log("extensions: Web Store page in %s not ready (network?)", StateKey(kind, profileID).UTF8String);
    }
    NSArray* waiters = [st.storeWaiters copy];
    [st.storeWaiters removeAllObjects];
    for (void (^w)(DewBrowser*) in waiters) {
      w(ok ? page : nil);
    }
  });
}

- (void)closeInternalPagesForKind:(DewProfileKind)kind profileID:(NSString*)profileID {
  DewProfileExtState* st = StateFor(kind, profileID);
  if (st.store) {
    [st.store close:YES];
    st.store = nil;
    st.storeReady = NO;
  }
  if (st.manager) {
    [st.manager close:YES];
    st.manager = nil;
    st.managerReady = NO;
  }
}

// MARK: Listing

- (void)listIsolated:(NSString*)profileID completion:(void (^)(NSArray<NSDictionary*>* _Nullable items, NSString* _Nullable error))completion {
  [self withIsolatedManager:profileID
                      block:^(DewBrowser* page) {
                        if (!page) {
                          completion(nil, @"management page not ready");
                          return;
                        }
                        Eval(page, kListJS, NO, ^(id value, NSString* error) {
                          NSArray* items = ParseList(value);
                          completion(items, items ? nil : (error ?: @"list failed"));
                        });
                      }];
}

- (void)extensionsOfIsolatedProfile:(NSString*)profileID
                         completion:(void (^)(NSArray<DewExtensionInfo*>* _Nullable list, NSString* _Nullable error))completion {
  [self listIsolated:profileID
          completion:^(NSArray<NSDictionary*>* items, NSString* error) {
            if (!items) {
              completion(nil, error);
              return;
            }
            NSMutableArray* list = [NSMutableArray array];
            for (NSDictionary* i in items) {
              DewExtensionInfo* info = [DewExtensionInfo new];
              info.identifier = i[@"id"] ?: @"";
              info.name = i[@"name"] ?: info.identifier;
              info.version = i[@"version"] ?: @"";
              info.extensionDescription = @"";
              info.enabled = [i[@"state"] isEqualToString:@"ENABLED"];
              info.unpacked = [i[@"location"] isEqualToString:@"UNPACKED"];
              info.permissions = @[];
              info.needsPermissionApproval = [i[@"escalated"] boolValue];
              [list addObject:info];
            }
            completion(list, nil);
          }];
}

/// Polls the isolated profile's list until `identifier` is (not) installed.
- (void)waitIsolated:(NSString*)profileID
           extension:(NSString*)identifier
           installed:(BOOL)installed
            deadline:(double)deadlineMs
          completion:(void (^)(BOOL ok, NSDictionary* _Nullable item))completion {
  __weak DewEngineCore* weakSelf = self;
  [self listIsolated:profileID
          completion:^(NSArray<NSDictionary*>* items, NSString*) {
            NSDictionary* item = nil;
            for (NSDictionary* i in items) {
              if ([i[@"id"] isEqualToString:identifier]) {
                item = i;
              }
            }
            if (items && (item != nil) == installed) {
              completion(YES, item);
              return;
            }
            if (NowMs() > deadlineMs || !weakSelf) {
              completion(NO, item);
              return;
            }
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 500 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
              [weakSelf waitIsolated:profileID extension:identifier installed:installed deadline:deadlineMs completion:completion];
            });
          }];
}

// MARK: Operations

static NSString* StoreInstallScript(NSString* identifier, NSString* manifest, NSString* name) {
  return [NSString stringWithFormat:@"(async () => { const id = %@; try { const r = await chrome.webstorePrivate.beginInstallWithManifest3({id, "
                                     "manifest: %@, localizedName: %@}); if (r && r !== 'success') return 'begin:' + r; "
                                     "await chrome.webstorePrivate.completeInstall(id); return 'ok'; } catch (e) { return 'error:' + "
                                     "((e && e.message) || String(e)); } })()",
                                    DewJSONStringLiteral(identifier), DewJSONStringLiteral(manifest), DewJSONStringLiteral(name)];
}

/// Runs the Web Store install script on `store`; `result` is 'ok', 'begin:<result>' or 'error:<message>' (or the
/// DevTools error when the call outlived its timeout — the install may still complete).
- (void)runStoreInstallOn:(DewBrowser*)store
                extension:(NSString*)identifier
                 manifest:(NSString*)manifest
                     name:(NSString*)name
               completion:(void (^)(NSString* result))completion {
  WhenNoDialog(^{
    [store setGhostOnScreenForDialogs:YES];
    // With patch 0032 Chrome asks Dew instead of its dialog: yes for exactly this extension from this page.
    DewExpectChromeExtensionPrompt(store, @"install", identifier, 120);
    Eval(store, StoreInstallScript(identifier, manifest, name), YES, ^(id value, NSString* error) {
      [store setGhostOnScreenForDialogs:NO];
      completion([value isKindOfClass:NSString.class] ? value : (error ?: @"no result"));
    });
  });
}

static BOOL StoreResultMayInstall(NSString* result) {
  // begin:* other than already_installed means Chrome won't install; DevTools timeouts may still complete.
  if ([result hasPrefix:@"begin:"]) {
    return [result containsString:@"already_installed"];
  }
  return ![result hasPrefix:@"error:"] || [result localizedCaseInsensitiveContainsString:@"already installed"];
}

- (void)isolated:(NSString*)profileID
    installFromStore:(DewExtensionInfo*)src
              report:(NSMutableArray<NSString*>*)report
                next:(void (^)(void))next {
  NSString* dir = [self installedDirectoryOfExtension:src.identifier];
  NSString* manifest = dir ? [NSString stringWithContentsOfFile:[dir stringByAppendingPathComponent:@"manifest.json"]
                                                       encoding:NSUTF8StringEncoding
                                                          error:nil]
                           : nil;
  if (!manifest.length) {
    [report addObject:[NSString stringWithFormat:@"install %@ (%@): no manifest in the shared profile", src.name, src.identifier]];
    next();
    return;
  }
  DewProfileExtState* st = StateFor(DewProfileKindIsolated, profileID);
  st.quietUntilMs = NowMs() + 120000;
  double t0 = NowMs();
  __weak DewEngineCore* weakSelf = self;
  [self withStorePageForKind:DewProfileKindIsolated
                   profileID:profileID
                   extension:src.identifier
                       block:^(DewBrowser* store) {
                         DewEngineCore* s = weakSelf;
                         if (!s || !store) {
                           [report addObject:[NSString stringWithFormat:@"install %@ (%@): Web Store page not available",
                                                                        src.name, src.identifier]];
                           next();
                           return;
                         }
                         [s runStoreInstallOn:store
                                    extension:src.identifier
                                     manifest:manifest
                                         name:src.name
                                   completion:^(NSString* result) {
                                     if (!StoreResultMayInstall(result)) {
                                       st.quietUntilMs = NowMs() + 5000;
                                       [report addObject:[NSString stringWithFormat:@"install %@ (%@) from the Web Store failed: %@",
                                                                                    src.name, src.identifier, result]];
                                       next();
                                       return;
                                     }
                                     [weakSelf waitIsolated:profileID
                                                  extension:src.identifier
                                                  installed:YES
                                                   deadline:NowMs() + 120000
                                                 completion:^(BOOL ok, NSDictionary* item) {
                                                   st.quietUntilMs = NowMs() + 8000;  // welcome tabs open right after the install
                                                   [report addObject:[NSString stringWithFormat:@"install %@ (%@) from the Web Store: %@ (%@, %.0f ms)",
                                                                                                src.name, src.identifier,
                                                                                                ok ? @"installed" : @"not installed",
                                                                                                result, NowMs() - t0]];
                                                   next();
                                                 }];
                                   }];
                       }];
}

- (void)isolated:(NSString*)profileID
    loadUnpacked:(DewExtensionInfo*)src
          report:(NSMutableArray<NSString*>*)report
            next:(void (^)(void))next {
  NSString* dir = [self installedDirectoryOfExtension:src.identifier];
  if (!dir.length) {
    [report addObject:[NSString stringWithFormat:@"load unpacked %@: directory unknown", src.name]];
    next();
    return;
  }
  [self withIsolatedManager:profileID
                      block:^(DewBrowser* page) {
                        if (!page) {
                          [report addObject:[NSString stringWithFormat:@"load unpacked %@: management page not ready", src.name]];
                          next();
                          return;
                        }
                        [page setPendingFileChooserPath:dir];
                        Eval(page, DewLoadUnpackedScript(dir), YES, ^(id value, NSString* error) {
                          NSDictionary* d = [value isKindOfClass:NSString.class]
                                                ? [NSJSONSerialization JSONObjectWithData:[value dataUsingEncoding:NSUTF8StringEncoding]
                                                                                  options:0
                                                                                    error:nil]
                                                : nil;
                          NSString* loaded = [d[@"id"] isKindOfClass:NSString.class] ? d[@"id"] : nil;
                          NSString* err = [d[@"err"] isKindOfClass:NSString.class] ? d[@"err"] : error;
                          [report addObject:[NSString stringWithFormat:@"load unpacked %@ (%@) from %@: %@", src.name, src.identifier,
                                                                       dir, [loaded isEqualToString:src.identifier]
                                                                                ? @"loaded"
                                                                                : [NSString stringWithFormat:@"FAILED id=%@ err=%@", loaded, err]]];
                          next();
                        });
                      }];
}

- (void)isolated:(NSString*)profileID
       setEnabled:(BOOL)enabled
        extension:(NSString*)identifier
             name:(NSString*)name
           report:(NSMutableArray<NSString*>*)report
             next:(void (^)(void))next {
  [self isolated:profileID setEnabled:enabled acceptingNewPermissions:NO extension:identifier name:name report:report next:next];
}

/// `acceptingNewPermissions`: the copy is disabled for new permissions the user accepted in Dew (for the shared copy, at
/// the same version): Chrome's re-enable confirmation is answered like the uninstall one.
- (void)isolated:(NSString*)profileID
                 setEnabled:(BOOL)enabled
    acceptingNewPermissions:(BOOL)accepting
                  extension:(NSString*)identifier
                       name:(NSString*)name
                     report:(NSMutableArray<NSString*>*)report
                       next:(void (^)(void))next {
  NSString* action = accepting ? @"enable with the accepted permissions" : enabled ? @"enable" : @"disable";
  [self withIsolatedManager:profileID
                      block:^(DewBrowser* page) {
                        NSString* js = [NSString stringWithFormat:@"chrome.management.setEnabled(%@, %@).then(() => 'ok', e => 'error:' + e.message)",
                                                                  DewJSONStringLiteral(identifier), enabled ? @"true" : @"false"];
                        if (!page) {
                          [report addObject:[NSString stringWithFormat:@"%@ %@: management page not ready", action, name]];
                          next();
                          return;
                        }
                        void (^run)(void) = ^{
                          if (accepting && DewEngineAsksExtensionPrompts()) {
                            // Chrome asks Dew instead of its dialog (patch 0032): yes for exactly this re-enable.
                            DewExpectChromeExtensionPrompt(page, @"reenable", identifier, 15);
                          } else if (accepting) {
                            [page setGhostOnScreenForDialogs:YES];
                            [page acceptChromeDialogWithin:10];
                          }
                          Eval(page, js, YES, ^(id value, NSString* error) {
                            if (accepting) {
                              [page setGhostOnScreenForDialogs:NO];
                            }
                            [report addObject:[NSString stringWithFormat:@"%@ %@ (%@): %@", action, name, identifier,
                                                                         [value isKindOfClass:NSString.class] ? value : (error ?: @"?")]];
                            next();
                          });
                        };
                        if (accepting) {
                          WhenNoDialog(run);
                        } else {
                          run();
                        }
                      }];
}

- (void)isolated:(NSString*)profileID
        uninstall:(NSString*)identifier
             name:(NSString*)name
           report:(NSMutableArray<NSString*>*)report
             next:(void (^)(void))next {
  __weak DewEngineCore* weakSelf = self;
  [self withIsolatedManager:profileID
                      block:^(DewBrowser* page) {
                        if (!page) {
                          [report addObject:[NSString stringWithFormat:@"uninstall %@: management page not ready", name]];
                          next();
                          return;
                        }
                        WhenNoDialog(^{
                          // Chrome confirms uninstalls from its WebUI; Dew already decided: accept it (invisible), or
                          // with patch 0032, answer Chrome's question for exactly this removal.
                          [page setGhostOnScreenForDialogs:YES];
                          if (DewEngineAsksExtensionPrompts()) {
                            DewExpectChromeExtensionPrompt(page, @"uninstall", identifier, 15);
                          } else {
                            [page acceptChromeDialogWithin:10];
                          }
                          NSString* js = [NSString stringWithFormat:@"chrome.management.uninstall(%@, {showConfirmDialog: true}).then(() => "
                                                                     "'ok', e => 'error:' + e.message)",
                                                                    DewJSONStringLiteral(identifier)];
                          Eval(page, js, YES, ^(id value, NSString* error) {
                            [page setGhostOnScreenForDialogs:NO];
                            [weakSelf waitIsolated:profileID
                                         extension:identifier
                                         installed:NO
                                          deadline:NowMs() + 10000
                                        completion:^(BOOL ok, NSDictionary*) {
                                          [report addObject:[NSString stringWithFormat:@"uninstall %@ (%@, gone from the shared profile): %@ (%@)",
                                                                                       name, identifier, ok ? @"removed" : @"STILL INSTALLED",
                                                                                       [value isKindOfClass:NSString.class] ? value : (error ?: @"?")]];
                                          next();
                                        }];
                          });
                        });
                      }];
}

// MARK: Sync

- (void)syncExtensionsOfIsolatedProfile:(NSString*)profileID
                              activeIDs:(NSSet<NSString*>*)activeIDs
                             completion:(void (^)(NSArray<NSString*>* report))completion {
  NSSet* active = [activeIDs copy] ?: [NSSet set];
  void (^finish)(NSArray*) = [completion copy];
  __weak DewEngineCore* weakSelf = self;
  EnqueueJob(^(void (^done)(void)) {
    DewEngineCore* s = weakSelf;
    if (!s || s.isQuitting || s.isShutDown) {
      finish(@[ @"engine shutting down" ]);
      done();
      return;
    }
    [s runSyncOfIsolatedProfile:profileID
                         active:active
                     completion:^(NSArray* report) {
                       for (NSString* line in report) {
                         Log("extension sync %s: %s", profileID.UTF8String, line.UTF8String);
                       }
                       finish(report);
                       done();
                     }];
  });
}

- (void)runSyncOfIsolatedProfile:(NSString*)profileID active:(NSSet<NSString*>*)active completion:(void (^)(NSArray* report))completion {
  NSMutableArray<NSString*>* report = [NSMutableArray array];
  __weak DewEngineCore* weakSelf = self;
  void (^finish)(void) = ^{
    [weakSelf closeInternalPagesForKind:DewProfileKindIsolated profileID:profileID];
    completion(report);
  };
  [self refreshExtensionsWithCompletion:^{
    DewEngineCore* s = weakSelf;
    if (!s) {
      completion(report);
      return;
    }
    if (!s.sharedExtensionListValid) {
      [report addObject:@"shared profile's extension list unavailable: nothing changed"];
      completion(report);
      return;
    }
    NSMutableDictionary<NSString*, DewExtensionInfo*>* shared = [NSMutableDictionary dictionary];
    for (DewExtensionInfo* e in s.installedExtensions) {
      shared[e.identifier] = e;
    }
    [s listIsolated:profileID
         completion:^(NSArray<NSDictionary*>* items, NSString* error) {
           DewEngineCore* s2 = weakSelf;
           if (!s2 || !items) {
             [report addObject:[NSString stringWithFormat:@"isolated profile's extension list unavailable (%@): nothing changed", error]];
             finish();
             return;
           }
           NSMutableDictionary<NSString*, NSDictionary*>* mine = [NSMutableDictionary dictionary];
           for (NSDictionary* i in items) {
             if ([i[@"id"] isKindOfClass:NSString.class]) {
               mine[i[@"id"]] = i;
             }
           }
           NSMutableArray<void (^)(void (^)(void))>* ops = [NSMutableArray array];
           // 1. Gone from the shared profile → uninstall (only copies Dew can have made: store / unpacked).
           for (NSString* identifier in [mine.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
             NSDictionary* i = mine[identifier];
             NSString* location = i[@"location"];
             if (!shared[identifier] && ([location isEqualToString:@"FROM_STORE"] || [location isEqualToString:@"UNPACKED"])) {
               NSString* name = i[@"name"] ?: identifier;
               [ops addObject:^(void (^next)(void)) {
                 [weakSelf isolated:profileID uninstall:identifier name:name report:report next:next];
               }];
             }
           }
           // 2. Active in the workspace: install what's missing, enable what's disabled.
           for (NSString* identifier in [active.allObjects sortedArrayUsingSelector:@selector(compare:)]) {
             DewExtensionInfo* src = shared[identifier];
             if (!src) {
               continue;
             }
             NSDictionary* i = mine[identifier];
             if (!i) {
               NSString* location = [s2 installLocationOfExtension:identifier];
               if (src.unpacked) {
                 [ops addObject:^(void (^next)(void)) {
                   [weakSelf isolated:profileID loadUnpacked:src report:report next:next];
                 }];
               } else if ([location isEqualToString:@"FROM_STORE"]) {
                 [ops addObject:^(void (^next)(void)) {
                   [weakSelf isolated:profileID installFromStore:src report:report next:next];
                 }];
               } else {
                 [report addObject:[NSString stringWithFormat:@"skip %@ (%@): installed as %@, neither Web Store nor unpacked",
                                                              src.name, identifier, location ?: @"?"]];
               }
             } else if ([i[@"escalated"] boolValue]) {
               // Its copy updated to a version asking for more: enabled only once the user accepted that version's
               // permissions in Dew (the shared copy enabled, or disabled by Dew's scope, at that version; Chrome's
               // re-enable dialog is then answered). Else it stays off until they do: Chrome would ask here.
               NSString* version = [i[@"version"] isKindOfClass:NSString.class] ? i[@"version"] : @"";
               if (!src.needsPermissionApproval && [src.version isEqualToString:version]) {
                 [ops addObject:^(void (^next)(void)) {
                   [weakSelf isolated:profileID setEnabled:YES acceptingNewPermissions:YES extension:identifier name:src.name
                               report:report next:next];
                 }];
               } else {
                 [report addObject:[NSString stringWithFormat:@"keep %@ (%@) off: version %@ asks for new permissions (shared %@%@)",
                                                              src.name, identifier, version, src.version,
                                                              src.needsPermissionApproval ? @", not accepted yet" : @""]];
               }
             } else if (![i[@"state"] isEqualToString:@"ENABLED"]) {
               [ops addObject:^(void (^next)(void)) {
                 [weakSelf isolated:profileID setEnabled:YES extension:identifier name:src.name report:report next:next];
               }];
             }
           }
           // 3. Not active in the workspace: disable its copy.
           for (NSString* identifier in [mine.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
             NSDictionary* i = mine[identifier];
             if (shared[identifier] && ![active containsObject:identifier] && [i[@"state"] isEqualToString:@"ENABLED"]) {
               NSString* name = shared[identifier].name;
               [ops addObject:^(void (^next)(void)) {
                 [weakSelf isolated:profileID setEnabled:NO extension:identifier name:name report:report next:next];
               }];
             }
           }
           if (!ops.count) {
             [report addObject:[NSString stringWithFormat:@"in sync (%lu active, %lu installed)", (unsigned long)active.count,
                                                          (unsigned long)mine.count]];
           }
           RunOps(ops, 0, finish);
         }];
  }];
}

- (BOOL)isIsolatedProfileSyncQuiet:(NSString*)profileID {
  DewProfileExtState* st = g_profileStates[StateKey(DewProfileKindIsolated, profileID)];
  return st && NowMs() < st.quietUntilMs;
}

// MARK: Mirror install into the shared profile

- (void)allowExtensionInIncognito:(NSString*)identifier
                inIsolatedProfile:(NSString*)profileID
                       completion:(void (^)(BOOL changed))completion {
  if (getenv("DEW_ENGINE_NO_INCOGNITO_EXTENSIONS")) {
    completion(NO);
    return;
  }
  // One script: allowed already, or not changeable → nothing; else allow it and wait for Chrome's reload (≤ 5 s).
  NSString* script = [NSString
      stringWithFormat:@"(async () => { const id = %@; const find = async () => (await chrome.developerPrivate.getExtensionsInfo("
                        "{includeDisabled: true, includeTerminated: true})).find(i => i.id === id); const i = await find(); "
                        "if (!i || !i.incognitoAccess || !i.incognitoAccess.isEnabled || i.incognitoAccess.isActive) return 'unchanged'; "
                        "await chrome.developerPrivate.updateExtensionConfiguration({extensionId: id, incognitoAccess: true}); "
                        "const t0 = Date.now(); let back = false; do { await new Promise(r => setTimeout(r, 100)); "
                        "const j = await find(); back = !!j && j.state === 'ENABLED'; } while (!back && Date.now() - t0 < 5000); "
                        "return 'reloaded in ' + (Date.now() - t0) + ' ms' + (back ? '' : ', not back'); })()",
                       DewJSONStringLiteral(identifier)];
  [self withIsolatedManager:profileID
                      block:^(DewBrowser* _Nullable page) {
                        if (!page) {
                          completion(NO);
                          return;
                        }
                        Eval(page, script, NO, ^(id value, NSString* error) {
                          NSString* result = [value isKindOfClass:NSString.class] ? value : nil;
                          BOOL changed = result && ![result isEqualToString:@"unchanged"];
                          if (changed || error) {
                            Log("extensions: %s allowed in incognito in isolated profile %s (opened on a private page): %s%s",
                                identifier.UTF8String, profileID.UTF8String, result.UTF8String ?: "", error.UTF8String ?: "");
                          }
                          completion(changed);
                        });
                      }];
}

- (void)mirrorWebStoreInstallToSharedProfile:(NSString*)identifier
                                    manifest:(NSString*)manifest
                                        name:(NSString*)name
                                 fromProfile:(NSString*)profileID {
  __weak DewEngineCore* weakSelf = self;
  NSString* manifestCopy = [manifest copy];
  NSString* nameCopy = [name copy];
  EnqueueJob(^(void (^done)(void)) {
    // The page's own install (in the isolated profile, with its dialog and download) goes first: one install at a time.
    [weakSelf waitIsolated:profileID
                 extension:identifier
                 installed:YES
                  deadline:NowMs() + 120000
                completion:^(BOOL installedThere, NSDictionary*) {
      DewEngineCore* s = weakSelf;
      if (!s || s.isQuitting || s.isShutDown) {
        done();
        return;
      }
      Log("extensions: %s %s in isolated profile %s; mirroring into the shared profile", identifier.UTF8String,
          installedThere ? "installed" : "not (yet) installed", profileID.UTF8String);
      [s refreshExtensionsWithCompletion:^{
        DewEngineCore* s2 = weakSelf;
        if (!s2 || [s2 extensionWithIdentifier:identifier]) {
          [s2 closeInternalPagesForKind:DewProfileKindIsolated profileID:profileID];
          done();  // already in the shared profile
          return;
        }
        [s2 withStorePageForKind:DewProfileKindShared
                       profileID:nil
                       extension:identifier
                           block:^(DewBrowser* store) {
                             DewEngineCore* s3 = weakSelf;
                             if (!s3 || !store) {
                               Log("extensions: mirror install of %s into the shared profile: no store page", identifier.UTF8String);
                               [s3 closeInternalPagesForKind:DewProfileKindShared profileID:nil];
                               done();
                               return;
                             }
                             [s3 suppressPostInstallTabsFor:60];
                             [s3 runStoreInstallOn:store
                                         extension:identifier
                                          manifest:manifestCopy
                                              name:nameCopy
                                        completion:^(NSString* result) {
                                          Log("extensions: mirror install of %s into the shared profile: %s", identifier.UTF8String,
                                              result.UTF8String);
                                          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
                                            DewEngineCore* s4 = weakSelf;
                                            [s4 closeInternalPagesForKind:DewProfileKindShared profileID:nil];
                                            [s4 closeInternalPagesForKind:DewProfileKindIsolated profileID:profileID];
                                            [s4 refreshExtensionsWithCompletion:^{
                                              DewEngineCore* s5 = weakSelf;
                                              [s5.delegate engineExtensionsDidChange:s5];
                                              done();
                                            }];
                                          });
                                        }];
                           }];
      }];
    }];
  });
}

// MARK: Install from a private page

- (void)installWebStoreExtensionInSharedProfile:(NSString*)identifier
                                       manifest:(NSString*)manifest
                                           name:(NSString*)name
                                     completion:(void (^)(BOOL installed, NSString* result))completion {
  __weak DewEngineCore* weakSelf = self;
  NSString* manifestCopy = [manifest copy];
  NSString* nameCopy = [name copy];
  void (^completionCopy)(BOOL, NSString*) = [completion copy];
  // Called once: by the job, or with "account closed" when the account's profile closes first.
  NSNumber* token = @(++g_nextPendingInstall);
  __block BOOL answered = NO;
  void (^finish)(BOOL, NSString*) = ^(BOOL installed, NSString* result) {
    if (answered) {
      return;
    }
    answered = YES;
    [g_pendingInstallFailures removeObjectForKey:token];
    completionCopy(installed, result);
  };
  if (!g_pendingInstallFailures) {
    g_pendingInstallFailures = [NSMutableDictionary dictionary];
  }
  g_pendingInstallFailures[token] = ^{
    Log("extensions: install of %s into the shared profile: the account's profile closed first", identifier.UTF8String);
    finish(NO, @"account closed");
  };
  EnqueueJob(^(void (^done)(void)) {
    DewEngineCore* s = weakSelf;
    if (!s || s.isQuitting || s.isShutDown) {
      finish(NO, @"quitting");
      done();
      return;
    }
    [s refreshExtensionsWithCompletion:^{
      DewEngineCore* s2 = weakSelf;
      if (!s2 || [s2 extensionWithIdentifier:identifier]) {
        finish(s2 != nil, @"already installed");
        done();
        return;
      }
      double t0 = NowMs();
      [s2 withStorePageForKind:DewProfileKindShared
                     profileID:nil
                     extension:identifier
                         block:^(DewBrowser* store) {
                           DewEngineCore* s3 = weakSelf;
                           if (!s3 || !store) {
                             Log("extensions: install of %s from a private page: no store page in the shared profile",
                                 identifier.UTF8String);
                             [s3 closeInternalPagesForKind:DewProfileKindShared profileID:nil];
                             finish(NO, @"no store page");
                             done();
                             return;
                           }
                           [s3 suppressPostInstallTabsFor:60];
                           [s3 runStoreInstallOn:store
                                       extension:identifier
                                        manifest:manifestCopy
                                            name:nameCopy
                                      completion:^(NSString* result) {
                                        [weakSelf storeAnsweredQuietInstall:identifier mayInstall:StoreResultMayInstall(result)];
                                        [weakSelf waitShared:identifier
                                                    deadline:NowMs() + (StoreResultMayInstall(result) ? 60000 : 0)
                                                  completion:^(BOOL installed) {
                                                    DewEngineCore* s4 = weakSelf;
                                                    Log("extensions: install of %s from a private page into the shared profile: %s "
                                                        "(%s, %.0f ms)", identifier.UTF8String, installed ? "installed" : "NOT installed",
                                                        result.UTF8String, NowMs() - t0);
                                                    [s4 closeInternalPagesForKind:DewProfileKindShared profileID:nil];
                                                    [s4.delegate engineExtensionsDidChange:s4];
                                                    finish(installed, result);
                                                    done();
                                                  }];
                                      }];
                         }];
    }];
  });
}

- (void)installWebStoreExtension:(NSString*)identifier
                        manifest:(NSString*)manifest
                            name:(NSString*)name
                      completion:(void (^)(BOOL installed, NSString* result))completion {
  // An import: the welcome / help tabs the extension opens on its own as it installs are closed unseen.
  [self beginQuietTabsForExtensionInstall:identifier];
  __weak DewEngineCore* weakSelf = self;
  NSString* identifierCopy = [identifier copy];
  void (^finish)(BOOL, NSString*) = [completion copy];
  [self installWebStoreExtensionInSharedProfile:identifier
                                       manifest:manifest
                                           name:name
                                     completion:^(BOOL installed, NSString* result) {
                                       [weakSelf endQuietTabsForExtensionInstall:identifierCopy installed:installed];
                                       finish(installed, result);
                                     }];
}

/// Polls the shared profile's list until `identifier` is installed (or the deadline passes).
- (void)waitShared:(NSString*)identifier deadline:(double)deadlineMs completion:(void (^)(BOOL installed))completion {
  __weak DewEngineCore* weakSelf = self;
  [self refreshExtensionsWithCompletion:^{
    DewEngineCore* s = weakSelf;
    if (!s || [s extensionWithIdentifier:identifier] || NowMs() > deadlineMs) {
      completion(s && [s extensionWithIdentifier:identifier]);
      return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 500 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
      [weakSelf waitShared:identifier deadline:deadlineMs completion:completion];
    });
  }];
}

@end
