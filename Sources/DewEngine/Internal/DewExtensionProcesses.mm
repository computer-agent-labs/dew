// Chromium patch 0102's exports (`dew_extension_processes_v1`, `dew_extension_reload_stopped_v1`): which extension each
// renderer runs and in which profile, and a stopped copy loaded again, from the engine itself (Chrome's ProcessMap and
// ExtensionRegistrar) for Task Manager, with no chrome://extensions page. Without them Task Manager leaves extension
// processes unnamed and can't load a stopped one again.
#import "DewInternal.h"

#include "DewExtensionProcesses.h"

using namespace dew;

namespace {

typedef void (*ProcessesDoneFn)(void* context, const char* json);

struct ProcessExports {
  void (*list)(void* context, ProcessesDoneFn done) = nullptr;
  int (*reload)(const char* profilePath, const char* extensionID) = nullptr;
};

const ProcessExports& Exports() {
  static const ProcessExports exports = [] {
    ProcessExports e;
    if (void* handle = FrameworkImage()) {
      e.list = (void (*)(void*, ProcessesDoneFn))EngineExport(handle, extprocesses::kListExport);
      e.reload = (int (*)(const char*, const char*))EngineExport(handle, extprocesses::kReloadExport);
    }
    return e;
  }();
  return exports;
}

// The engine answers synchronously, before its call returns.
void OnProcesses(void* context, const char* json) {
  *static_cast<NSString* __strong*>(context) = json ? [NSString stringWithUTF8String:json] : nil;
}

}  // namespace

@implementation DewEngineCore (ExtensionProcesses)

- (nullable NSArray<NSDictionary<NSString*, id>*>*)extensionProcesses {
  if (!Exports().list || !NSThread.isMainThread || self.isQuitting || self.isShutDown || [self noAccountOpen]) {
    return nil;
  }
  NSString* json = nil;
  Exports().list(&json, OnProcesses);
  NSMutableDictionary<NSString*, NSString*>* isolated = [NSMutableDictionary dictionary];
  NSString* root = [self resolvedRoot];
  for (NSString* profileID in self.loadedIsolatedProfileIDs) {
    isolated[profileID] = [root stringByAppendingPathComponent:[self isolatedProfileFolderName:profileID]];
  }
  return extprocesses::Attribute(json, [self sharedProfilePath], isolated);
}

- (NSInteger)reloadStoppedExtension:(NSString*)identifier inIsolatedProfile:(nullable NSString*)profileID {
  if (!Exports().reload || !identifier.length || !NSThread.isMainThread || self.isQuitting || self.isShutDown ||
      [self noAccountOpen]) {
    return extprocesses::kReloadUnavailable;
  }
  // The folder the profile was made with (its cache_path), as `extensionProcesses` matches it; a workspace profile that
  // isn't loaded has nothing running, so nothing stopped, and isn't loaded for this.
  NSString* path;
  if (profileID.length) {
    if (![self.loadedIsolatedProfileIDs containsObject:profileID]) {
      return extprocesses::kReloadNoProfile;
    }
    path = [[self resolvedRoot] stringByAppendingPathComponent:[self isolatedProfileFolderName:profileID]];
  } else {
    path = [self sharedProfilePath];
  }
  const int result = Exports().reload(path.fileSystemRepresentation, identifier.UTF8String);
  if (result == extprocesses::kReloadStarted) {
    Log("extensions: reloading stopped %s in %s", identifier.UTF8String,
        profileID.length ? profileID.UTF8String : "the shared profile");
  }
  return result;
}

@end
