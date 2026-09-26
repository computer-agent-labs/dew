// DewEngineCore extensions management (M-E3). Initial version: unpacked management via the browser pipe.
#import "DewInternal.h"

using namespace dew;

static NSArray<DewExtensionInfo*>* g_extensions = @[];

@implementation DewEngineCore (Extensions)

- (void)extensionsStarted {
}

- (NSArray<DewExtensionInfo*>*)installedExtensions {
  return g_extensions;
}

- (void)refreshExtensionsWithCompletion:(void (^)(void))completion {
  [self browserDevToolsMethod:@"Extensions.getExtensions"
                   paramsJSON:nil
                    sessionID:nil
                   completion:^(NSString* json, NSString* error) {
                     NSDictionary* d = json ? [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding]
                                                                             options:0
                                                                               error:nil]
                                            : nil;
                     NSMutableArray* list = [NSMutableArray array];
                     for (NSDictionary* e in d[@"extensions"]) {
                       DewExtensionInfo* info = [DewExtensionInfo new];
                       info.identifier = e[@"id"];
                       info.name = e[@"name"] ?: @"";
                       info.version = e[@"version"] ?: @"";
                       info.extensionDescription = @"";
                       info.enabled = [e[@"enabled"] boolValue];
                       info.unpacked = YES;
                       info.permissions = @[];
                       [list addObject:info];
                     }
                     g_extensions = list;
                     completion();
                   }];
}

- (void)setExtension:(NSString*)identifier enabled:(BOOL)enabled completion:(void (^)(NSString*))completion {
  completion(@"not implemented");
}

- (void)uninstallExtension:(NSString*)identifier completion:(void (^)(NSString*))completion {
  NSString* params = [NSString stringWithFormat:@"{\"id\":\"%@\"}", identifier];
  [self browserDevToolsMethod:@"Extensions.uninstall"
                   paramsJSON:params
                    sessionID:nil
                   completion:^(NSString* json, NSString* error) {
                     completion(error);
                   }];
}

- (void)loadUnpackedExtensionAtPath:(NSString*)path completion:(void (^)(NSString*, NSString*))completion {
  NSData* p = [NSJSONSerialization dataWithJSONObject:@{@"path" : path} options:0 error:nil];
  [self browserDevToolsMethod:@"Extensions.loadUnpacked"
                   paramsJSON:[[NSString alloc] initWithData:p encoding:NSUTF8StringEncoding]
                    sessionID:nil
                   completion:^(NSString* json, NSString* error) {
                     NSDictionary* d = json ? [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding]
                                                                             options:0
                                                                               error:nil]
                                            : nil;
                     completion(d[@"id"], error);
                   }];
}

- (DewExtensionActionState*)actionStateForExtension:(NSString*)identifier tab:(DewBrowser*)tab {
  return nil;
}

- (void)openHostedExtensionPopup:(NSString*)identifier
                          forTab:(DewBrowser*)tab
                      completion:(void (^)(DewBrowser*, NSString*))completion {
  completion(nil, @"not implemented");
}

@end
