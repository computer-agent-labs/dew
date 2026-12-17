// Chromium patch 0102's answer (`dew_extension_processes_v1`, docs/engine-cef-patches/pending/
// 0102-extension-processes-for-embedder.patch) read for Task Manager, as pure code: which extension each renderer runs,
// and in which of Dew's profiles. CEF-free, for DewExtensionProcesses.mm and DewEngineTests.
#pragma once

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

namespace dew::extprocesses {

// The patch's exports, by their names without the dew_ prefix (DewPatchExports.h).
constexpr const char* kListExport = "extension_processes_v1";
constexpr const char* kReloadExport = "extension_reload_stopped_v1";

// dew_extension_reload_stopped_v1's answers.
constexpr int kReloadUnavailable = -2;  // the app's own: no patch 0102, no account open, quitting
constexpr int kReloadNoProfile = -1;
constexpr int kReloadNotStopped = 0;
constexpr int kReloadStarted = 1;

// A folder as Chromium and Dew may each spell it (a link in the path, a trailing slash): compared resolved.
inline NSString* Folder(NSString* path) {
  return path.stringByResolvingSymlinksInPath.stringByStandardizingPath;
}

// The engine's JSON as DewEngineCore's `extensionProcesses` items: `clientID` (the renderer's --renderer-client-id),
// `pid`, `extensionID`, `name`, `component` and `profileID` ("" for the shared profile, else the workspace profile's id).
// A process is its profile's whether it runs in the profile or in its off-the-record twin (a private page's), as a
// private page's extensions are its parent profile's. One in a profile that is neither `sharedFolder` nor a folder of
// `isolatedFolders` (profile id → folder) is left out: Task Manager couldn't say whose copy it is. Nil when `json`
// isn't the engine's list.
inline NSArray<NSDictionary<NSString*, id>*>* _Nullable Attribute(NSString* _Nullable json, NSString* sharedFolder,
                                                                   NSDictionary<NSString*, NSString*>* isolatedFolders) {
  id parsed = json ? [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding] options:0
                                                       error:nil]
                   : nil;
  if (![parsed isKindOfClass:NSArray.class]) {
    return nil;
  }
  NSMutableDictionary<NSString*, NSString*>* byFolder = [NSMutableDictionary dictionary];
  byFolder[Folder(sharedFolder)] = @"";
  [isolatedFolders enumerateKeysAndObjectsUsingBlock:^(NSString* profileID, NSString* folder, BOOL*) {
    byFolder[Folder(folder)] = profileID;
  }];
  NSMutableArray<NSDictionary<NSString*, id>*>* out = [NSMutableArray array];
  for (NSDictionary* item in (NSArray*)parsed) {
    if (![item isKindOfClass:NSDictionary.class]) {
      continue;
    }
    NSNumber* clientID = [item[@"process"] isKindOfClass:NSNumber.class] ? item[@"process"] : nil;
    NSString* identifier = [item[@"id"] isKindOfClass:NSString.class] ? item[@"id"] : nil;
    NSString* folder = [item[@"profile"] isKindOfClass:NSString.class] ? item[@"profile"] : nil;
    NSString* profileID = folder.length ? byFolder[Folder(folder)] : nil;
    if (!clientID || !identifier.length || !profileID) {
      continue;
    }
    NSString* name = [item[@"name"] isKindOfClass:NSString.class] ? item[@"name"] : @"";
    NSNumber* pid = [item[@"pid"] isKindOfClass:NSNumber.class] ? item[@"pid"] : @0;
    BOOL component = [item[@"component"] isKindOfClass:NSNumber.class] && [item[@"component"] boolValue];
    [out addObject:@{
      @"clientID" : clientID,
      @"pid" : pid,
      @"extensionID" : identifier,
      @"name" : name,
      @"component" : @(component),
      @"profileID" : profileID,
    }];
  }
  return out;
}

}  // namespace dew::extprocesses

NS_ASSUME_NONNULL_END
