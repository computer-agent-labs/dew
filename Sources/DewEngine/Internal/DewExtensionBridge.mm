// One extension, Chromium's, for pages Dew shows in another engine (Chromium patch 0077): the patch's exports, as
// DewExtensionBridge (DewEngineCore.h). Without them `available` is NO and every call does nothing.

#import "DewInternal.h"

using namespace dew;

namespace {

using HandlerFn = void (*)(const char* event_json);
using DoneFn = void (*)(void* context, int ok, const char* json);

struct BridgeExports {
  void (*setHandler)(HandlerFn) = nullptr;
  bool (*setStandIn)(int, bool) = nullptr;
  bool (*open)(int, const char*, const char*, bool, int, const char*, char*, size_t) = nullptr;
  bool (*post)(const char*, const char*, bool) = nullptr;
  bool (*close)(const char*, const char*) = nullptr;
  bool (*pending)(const char*) = nullptr;
  bool (*storage)(int, const char*, const char*, const char*, const char*, bool, void*, DoneFn) = nullptr;
  bool (*injectDone)(int, const char*) = nullptr;
  bool (*captureDone)(int, const char*, const char*) = nullptr;
  bool (*placeholder)(int, const char*, const char*) = nullptr;
  bool (*canAccess)(int, const char*, const char*) = nullptr;
  bool (*tabCallDone)(int, const char*, int) = nullptr;
  bool (*state)(int, const char*, void*, DoneFn) = nullptr;
  // Optional (an engine from before them has neither): a page's subframes, and a stand-in's tab id.
  bool (*frame)(int, const char*, const char*) = nullptr;
  int (*tabID)(int) = nullptr;
  bool complete() const {
    return setHandler && setStandIn && open && post && close && pending && storage && injectDone && captureDone && placeholder &&
           canAccess && tabCallDone && state;
  }
};

const BridgeExports& Exports() {
  static const BridgeExports exports = [] {
    BridgeExports e;
    void* handle = FrameworkImage();
    if (!handle) {
      return e;
    }
    e.setHandler = (void (*)(HandlerFn))EngineExport(handle, "extension_bridge_set_handler_v1");
    e.setStandIn = (bool (*)(int, bool))EngineExport(handle, "extension_bridge_set_stand_in_v1");
    e.open = (bool (*)(int, const char*, const char*, bool, int, const char*, char*, size_t))EngineExport(
        handle, "extension_bridge_open_v1");
    e.post = (bool (*)(const char*, const char*, bool))EngineExport(handle, "extension_bridge_post_v1");
    e.close = (bool (*)(const char*, const char*))EngineExport(handle, "extension_bridge_close_v1");
    e.pending = (bool (*)(const char*))EngineExport(handle, "extension_bridge_response_pending_v1");
    e.storage = (bool (*)(int, const char*, const char*, const char*, const char*, bool, void*, DoneFn))EngineExport(
        handle, "extension_storage_v1");
    e.injectDone = (bool (*)(int, const char*))EngineExport(handle, "extension_bridge_inject_done_v1");
    e.captureDone = (bool (*)(int, const char*, const char*))EngineExport(handle, "extension_bridge_capture_done_v1");
    e.placeholder = (bool (*)(int, const char*, const char*))EngineExport(handle, "extension_bridge_load_placeholder_v1");
    e.canAccess = (bool (*)(int, const char*, const char*))EngineExport(handle, "extension_bridge_can_access_v1");
    e.tabCallDone = (bool (*)(int, const char*, int))EngineExport(handle, "extension_bridge_tab_call_done_v1");
    e.state = (bool (*)(int, const char*, void*, DoneFn))EngineExport(handle, "extension_state_v1");
    e.frame = (bool (*)(int, const char*, const char*))EngineExport(handle, "extension_bridge_frame_v1");
    e.tabID = (int (*)(int))EngineExport(handle, "extension_bridge_tab_id_v1");
    if (!e.complete()) {
      e = BridgeExports();
    }
    return e;
  }();
  return exports;
}

void (^g_handler)(NSDictionary*) = nil;

// Events come from a sequence of the engine's own, in order (a message or a storage change can be megabytes): each is
// parsed there and handed to the main thread, in the order it came, with its size ("bytes"). An engine from before
// calls on the main thread (Chrome's UI thread), which handles it there.
void Event(const char* json) {
  if (!json) {
    return;
  }
  NSData* data = [NSData dataWithBytes:json length:strlen(json)];
  if (NSThread.isMainThread) {
    if (!g_handler) {
      return;
    }
    NSDictionary* event = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if ([event isKindOfClass:[NSDictionary class]]) {
      g_handler(event);
    }
    return;
  }
  NSDictionary* parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
  if (![parsed isKindOfClass:[NSDictionary class]]) {
    return;
  }
  NSMutableDictionary* event = [parsed mutableCopy];
  event[@"bytes"] = @(data.length);
  dispatch_async(dispatch_get_main_queue(), ^{
    if (g_handler) {
      g_handler(event);
    }
  });
}

// An answer comes on the events' sequence, so it reaches the main thread in its place among them (a storage change before
// the answer to the call that made it); on the main thread from an engine from before.
void Done(void* context, int ok, const char* json) {
  void (^completion)(BOOL, NSString*) = (__bridge_transfer void (^)(BOOL, NSString*))context;
  NSString* text = json ? ([NSString stringWithUTF8String:json] ?: @"null") : @"null";
  if (NSThread.isMainThread) {
    completion(ok != 0, text);
    return;
  }
  dispatch_async(dispatch_get_main_queue(), ^{
    completion(ok != 0, text);
  });
}

}  // namespace

@implementation DewExtensionBridge

+ (BOOL)available {
  return Exports().complete();
}

+ (void)setEventHandler:(void (^)(NSDictionary*))handler {
  if (!Exports().complete() || !NSThread.isMainThread) {
    return;
  }
  g_handler = [handler copy];
  Exports().setHandler(handler ? &Event : nullptr);
}

+ (BOOL)setStandIn:(BOOL)standIn browser:(NSInteger)browserIdentifier {
  if (!Exports().complete() || !Exports().setStandIn((int)browserIdentifier, standIn)) {
    return NO;
  }
  // Nothing of the site for it from Dew's side either: no icon fetched.
  [DewBrowser liveBrowserWithCEFIdentifier:browserIdentifier].dewStandIn = standIn;
  return YES;
}

+ (BOOL)loadPlaceholderInBrowser:(NSInteger)browserIdentifier url:(NSURL*)url title:(NSString*)title {
  return Exports().complete() && url.absoluteString &&
         Exports().placeholder((int)browserIdentifier, url.absoluteString.UTF8String, (title ?: @"").UTF8String);
}

+ (NSString*)openPortInBrowser:(NSInteger)browserIdentifier
                     extension:(NSString*)extensionID
                         frame:(NSDictionary*)frame
                extensionFrame:(BOOL)extensionFrame
                       connect:(BOOL)connect
                          name:(NSString*)name {
  if (!Exports().complete()) {
    return nil;
  }
  NSString* frameJSON = nil;
  if (frame) {
    if (![NSJSONSerialization isValidJSONObject:frame]) {
      return nil;
    }
    NSData* data = [NSJSONSerialization dataWithJSONObject:frame options:0 error:nil];
    frameJSON = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
    if (!frameJSON) {
      return nil;
    }
  }
  char port[128] = {0};
  if (!Exports().open((int)browserIdentifier, extensionID.UTF8String, frameJSON.UTF8String, extensionFrame, connect ? 1 : 0,
                      name.UTF8String, port, sizeof(port))) {
    return nil;
  }
  return [NSString stringWithUTF8String:port];
}

+ (BOOL)postOnPort:(NSString*)port json:(NSString*)json userGesture:(BOOL)userGesture {
  return Exports().complete() && Exports().post(port.UTF8String, json.UTF8String, userGesture);
}

+ (BOOL)closePort:(NSString*)port error:(NSString*)error {
  return Exports().complete() && Exports().close(port.UTF8String, error.UTF8String);
}

+ (BOOL)responsePendingOnPort:(NSString*)port {
  return Exports().complete() && Exports().pending(port.UTF8String);
}

+ (BOOL)answerInjection:(NSInteger)request frames:(NSArray<NSDictionary*>*)frames error:(NSString*)error {
  if (!Exports().complete()) {
    return NO;
  }
  id answer = error ? (id) @{@"error" : error} : (id)(frames ?: @[]);
  if (![NSJSONSerialization isValidJSONObject:answer]) {
    answer = @{@"error" : @"The page's answer isn't JSON."};
  }
  NSData* data = [NSJSONSerialization dataWithJSONObject:answer options:0 error:nil];
  NSString* json = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : @"{\"error\":\"unreadable\"}";
  return Exports().injectDone((int)request, json.UTF8String);
}

+ (BOOL)canAccessInBrowser:(NSInteger)browserIdentifier extension:(NSString*)extensionID url:(NSURL*)url {
  return Exports().complete() && url.absoluteString &&
         Exports().canAccess((int)browserIdentifier, extensionID.UTF8String, url.absoluteString.UTF8String);
}

+ (BOOL)reportFrameInBrowser:(NSInteger)browserIdentifier extension:(NSString*)extensionID event:(NSString*)json {
  return Exports().complete() && Exports().frame && json.UTF8String &&
         Exports().frame((int)browserIdentifier, extensionID.UTF8String, json.UTF8String);
}

+ (NSInteger)tabIDOfBrowser:(NSInteger)browserIdentifier {
  return Exports().complete() && Exports().tabID ? Exports().tabID((int)browserIdentifier) : -1;
}

+ (BOOL)answerCapture:(NSInteger)request dataURL:(NSString*)dataURL error:(NSString*)error {
  return Exports().complete() && Exports().captureDone((int)request, dataURL.UTF8String, error.UTF8String);
}

+ (BOOL)answerTabCall:(NSInteger)request error:(NSString*)error madeBrowser:(NSInteger)madeBrowser {
  return Exports().complete() && Exports().tabCallDone((int)request, error.UTF8String, (int)madeBrowser);
}

+ (BOOL)storageInBrowser:(NSInteger)browserIdentifier
               extension:(NSString*)extensionID
                    area:(NSString*)area
               operation:(NSString*)operation
           argumentsJSON:(NSString*)argumentsJSON
       fromContentScript:(BOOL)fromContentScript
              completion:(void (^)(BOOL, NSString*))completion {
  if (!Exports().complete() || !completion) {
    return NO;
  }
  void* context = (__bridge_retained void*)[completion copy];
  if (!Exports().storage((int)browserIdentifier, extensionID.UTF8String, area.UTF8String, operation.UTF8String,
                         argumentsJSON.UTF8String, fromContentScript, context, &Done)) {
    (void)(__bridge_transfer id)context;
    return NO;
  }
  return YES;
}

+ (BOOL)extensionStateInBrowser:(NSInteger)browserIdentifier
                      extension:(NSString*)extensionID
                     completion:(void (^)(BOOL, NSString*))completion {
  if (!Exports().complete() || !completion) {
    return NO;
  }
  void* context = (__bridge_retained void*)[completion copy];
  if (!Exports().state((int)browserIdentifier, extensionID.UTF8String, context, &Done)) {
    (void)(__bridge_transfer id)context;
    return NO;
  }
  return YES;
}

@end
