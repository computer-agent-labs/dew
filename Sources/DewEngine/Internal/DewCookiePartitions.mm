// Chromium's cookies with their partition, and which sites' cookies changed (pending Chromium patch 0119).
//
// CEF's cookie visitor reports partitioned (CHIPS) and nonce-keyed cookies as plain ones. With the patch's exports the
// engine reads a profile's cookies with each one's partition (`readCookiesForProfile` uses it for profiles on disk, and
// never falls back to the visitor there), and hears which watched sites' cookies changed: the site only, never a cookie's
// name or value. Without the exports the read is CEF's visitor's, partitions unknown, and nothing is watched.

#import "DewInternal.h"

#include <map>
#include <string>
#include <vector>

#include "DewPatchExports.h"

namespace {

struct DewCookieV1 {
  const char* name;
  const char* value;
  const char* domain;
  const char* path;
  int secure;
  int httponly;
  int same_site;
  int priority;
  double creation;
  double last_access;
  int has_expires;
  double expires;
  int partitioned;
  const char* partition_site;
  int cross_site_ancestor;
  int opaque;
};

using CookiesDone = void (*)(void* context, bool ok, const DewCookieV1* cookies, size_t count);
using CookiesChanged = void (*)(void* context, const char* const* sites, size_t count, bool missed);

struct CookiePartitionExports {
  bool (*read)(const char*, void*, CookiesDone) = nullptr;
  bool (*watch)(const char*, const char* const*, size_t, void*, CookiesChanged) = nullptr;
  bool (*unwatch)(const char*) = nullptr;
  bool all() const { return read && watch && unwatch; }
};

const CookiePartitionExports& Exports() {
  static const CookiePartitionExports exports = [] {
    CookiePartitionExports e;
    void* image = dew::FrameworkImage();
    e.read = reinterpret_cast<decltype(e.read)>(dew::PatchExport(image, "cookies_v1"));
    e.watch = reinterpret_cast<decltype(e.watch)>(dew::PatchExport(image, "cookies_watch_v1"));
    e.unwatch = reinterpret_cast<decltype(e.unwatch)>(dew::PatchExport(image, "cookies_unwatch_v1"));
    if (!e.all()) {
      return CookiePartitionExports();  // all or nothing: a partial set is an engine Dew doesn't know
    }
    return e;
  }();
  return exports;
}

NSDate* _Nullable Date(double seconds) {
  return seconds > 0 ? [NSDate dateWithTimeIntervalSince1970:seconds] : nil;
}

DewCookie* CookieFrom(const DewCookieV1& c) {
  DewCookie* cookie = [[DewCookie alloc] init];
  cookie.name = @(c.name ?: "");
  cookie.value = @(c.value ?: "");
  cookie.domain = @(c.domain ?: "");
  cookie.path = @(c.path ?: "");
  cookie.secure = c.secure != 0;
  cookie.httpOnly = c.httponly != 0;
  switch (c.same_site) {
    case 1:
      cookie.sameSite = DewCookieSameSiteNone;
      break;
    case 2:
      cookie.sameSite = DewCookieSameSiteLax;
      break;
    case 3:
      cookie.sameSite = DewCookieSameSiteStrict;
      break;
    default:
      cookie.sameSite = DewCookieSameSiteUnspecified;
      break;
  }
  cookie.priority = c.priority < 0 ? DewCookiePriorityLow : c.priority > 0 ? DewCookiePriorityHigh : DewCookiePriorityMedium;
  cookie.expires = c.has_expires ? Date(c.expires) : nil;
  cookie.creation = Date(c.creation);
  cookie.lastAccess = Date(c.last_access);
  if (c.partitioned) {
    cookie.partitionKey = c.opaque ? @"" : @(c.partition_site ?: "");
  }
  return cookie;
}

/// One read's completion, until the engine calls back.
struct PendingRead {
  void (^done)(NSArray<DewCookie*>* _Nullable);
};

void CookiesRead(void* context, bool ok, const DewCookieV1* cookies, size_t count) {
  PendingRead* pending = static_cast<PendingRead*>(context);
  NSMutableArray<DewCookie*>* list = nil;
  if (ok) {
    list = [NSMutableArray arrayWithCapacity:count];
    for (size_t i = 0; i < count; ++i) {
      [list addObject:CookieFrom(cookies[i])];
    }
  }
  void (^done)(NSArray<DewCookie*>* _Nullable) = pending->done;
  delete pending;
  NSArray* result = [list copy];
  dispatch_async(dispatch_get_main_queue(), ^{
    done(result);
  });
}

/// A read with partitions asked again at most this many times in all, once more after this long when the network service
/// went before it answered; and ended (failed) after `kReadLimit` whatever it waits for.
constexpr int kReadTries = 3;
constexpr int64_t kReadRetryDelay = 500 * NSEC_PER_MSEC;
constexpr int64_t kReadLimit = 15 * NSEC_PER_SEC;
NSInteger gReadsAskedAgain = 0;

}  // namespace

/// One read with partitions, until it ends: `done` runs once.
@interface DewCookieRead : NSObject
- (instancetype)initWithDone:(void (^)(NSArray<DewCookie*>* _Nullable))done;
- (void)finish:(NSArray<DewCookie*>* _Nullable)cookies;
@property(nonatomic, readonly) BOOL finished;
@end

@implementation DewCookieRead {
  void (^_done)(NSArray<DewCookie*>* _Nullable);
}
- (instancetype)initWithDone:(void (^)(NSArray<DewCookie*>* _Nullable))done {
  if ((self = [super init])) {
    _done = [done copy];
  }
  return self;
}
- (void)finish:(NSArray<DewCookie*>* _Nullable)cookies {
  if (_finished) {
    return;
  }
  _finished = YES;
  void (^done)(NSArray<DewCookie*>* _Nullable) = _done;
  _done = nil;
  done(cookies);
}
@end

namespace {

/// Each watched profile's handler, by its folder. The engine's context for a profile is its folder's entry here.
std::map<std::string, void (^)(NSArray<NSString*>*, BOOL)>& Handlers() {
  static auto* handlers = new std::map<std::string, void (^)(NSArray<NSString*>*, BOOL)>();
  return *handlers;
}

void CookiesChangedOnSites(void* context, const char* const* sites, size_t count, bool missed) {
  const std::string path = static_cast<const char*>(context);
  NSMutableArray<NSString*>* names = [NSMutableArray arrayWithCapacity:count];
  for (size_t i = 0; i < count; ++i) {
    if (sites[i]) {
      [names addObject:@(sites[i])];
    }
  }
  dispatch_async(dispatch_get_main_queue(), ^{
    auto it = Handlers().find(path);
    if (it != Handlers().end()) {
      it->second(names, missed);
    }
  });
}

/// The folder of a profile on disk (none for a private page's off-the-record profile, or one not loaded yet).
std::string ProfileFolder(DewEngineCore* engine, DewProfileKind kind, NSString* _Nullable profileID) {
  CefRefPtr<CefRequestContext> context = [engine existingRequestContextForKind:kind profileID:profileID];
  if (!context || dew::IsOffTheRecordCachePath(context->GetCachePath())) {
    return std::string();
  }
  return context->GetCachePath().ToString();
}

/// The engine's context strings: one per folder, kept for the engine's life (it may call back after an unwatch).
const char* FolderContext(const std::string& path) {
  static auto* folders = new std::map<std::string, std::string>();
  return folders->emplace(path, path).first->second.c_str();
}

/// One try of `read`. The engine refuses a profile that isn't loaded yet (a separate-cookies profile's context loads
/// it asynchronously, so a read can come before it): it's waited for (`whenProfileReady`). The network service going
/// before it answered: asked again a moment later. Past `kReadTries`, or with the profile gone, the read fails.
void TryRead(__weak DewEngineCore* weakEngine,
             DewProfileKind kind,
             NSString* _Nullable profileID,
             DewCookieRead* read,
             int tries) {
  DewEngineCore* engine = weakEngine;
  const std::string path = engine && !read.finished ? ProfileFolder(engine, kind, profileID) : std::string();
  if (path.empty()) {
    [read finish:nil];
    return;
  }
  const bool last = tries + 1 >= kReadTries;
  PendingRead* pending = new PendingRead{^(NSArray<DewCookie*>* _Nullable cookies) {
    if (cookies || last) {
      [read finish:cookies];
      return;
    }
    ++gReadsAskedAgain;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, kReadRetryDelay), dispatch_get_main_queue(), ^{
      TryRead(weakEngine, kind, profileID, read, tries + 1);
    });
  }};
  if (Exports().read(path.c_str(), pending, &CookiesRead)) {
    return;
  }
  delete pending;
  if (last || [engine noAccountOpen]) {
    [read finish:nil];
    return;
  }
  ++gReadsAskedAgain;
  [engine whenProfileReady:kind
                 profileID:profileID
                       run:^{
                         TryRead(weakEngine, kind, profileID, read, tries + 1);
                       }];
}

}  // namespace

namespace dew {

bool CookiePartitionsSupported() {
  return Exports().all();
}

bool ReadCookiesWithPartitions(DewEngineCore* engine,
                               DewProfileKind kind,
                               NSString* _Nullable profileID,
                               void (^done)(NSArray<DewCookie*>* _Nullable)) {
  if (!Exports().all() || ProfileFolder(engine, kind, profileID).empty()) {
    return false;
  }
  DewCookieRead* read = [[DewCookieRead alloc] initWithDone:done];
  // A wait that never ends (a profile's wait dropped with its context, as the account closes): the read fails.
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, kReadLimit), dispatch_get_main_queue(), ^{
    [read finish:nil];
  });
  TryRead(engine, kind, profileID, read, 0);
  return true;
}

}  // namespace dew

@implementation DewEngineCore (CookiePartitions)

+ (NSInteger)cookieReadsAskedAgain {
  return gReadsAskedAgain;
}

- (BOOL)knowsCookiePartitionsForProfile:(DewProfileKind)kind profileID:(NSString*)profileID {
  return Exports().all() && !ProfileFolder(self, kind, profileID).empty();
}

- (BOOL)watchCookieChangesForProfile:(DewProfileKind)kind
                           profileID:(NSString*)profileID
                               sites:(NSArray<NSString*>*)sites
                             handler:(void (^)(NSArray<NSString*>*, BOOL))handler {
  const std::string path = ProfileFolder(self, kind, profileID);
  if (!Exports().all() || path.empty()) {
    return NO;
  }
  std::vector<std::string> names;
  for (NSString* site in sites ?: @[]) {
    names.push_back(dew::ToStd(site));
  }
  std::vector<const char*> list;
  for (const std::string& name : names) {
    list.push_back(name.c_str());
  }
  // Null (every site) and an empty list (no site) differ: an empty list still passes a pointer.
  static const char* const kNoSite = nullptr;
  const char* const* passed = sites ? (list.empty() ? &kNoSite : list.data()) : nullptr;
  const BOOL watching = Exports().watch(path.c_str(), passed, list.size(), const_cast<char*>(FolderContext(path)),
                                        &CookiesChangedOnSites);
  if (watching) {
    Handlers()[path] = [handler copy];
  }
  return watching;
}

- (void)unwatchCookieChangesForProfile:(DewProfileKind)kind profileID:(NSString*)profileID {
  const std::string path = ProfileFolder(self, kind, profileID);
  if (!Exports().all() || path.empty()) {
    return;
  }
  Exports().unwatch(path.c_str());
  Handlers().erase(path);
}

@end
