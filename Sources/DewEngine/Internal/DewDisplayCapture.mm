// Screen sharing picked in the app (Chromium patch 0053, docs/engine-cef-patches/pending): a getDisplayMedia request is
// answered with the source the person picked in Dew's picker, one of Dew's pages (tab capture) or a window or a screen
// picked next in macOS's own picker (SCContentSharingPicker, Chromium's UseSCContentSharingPicker). Each share then
// reports to the page that runs it (DewBrowser's screenShare*): started, switched to another page, ended. An
// extension's capture of a page (chrome.tabCapture) reports to the page captured (isCapturedByExtension). What an
// extension asks to record (chrome.desktopCapture) is picked the same way (DewDesktopPickRequest). Without the
// patch the app keeps its Allow / Don't allow card and CEF shares the whole first screen.
#import "DewInternal.h"

#include <dlfcn.h>
#include <stdlib.h>

#include <vector>

using namespace dew;

namespace {

struct DisplayCaptureExports {
  int (*setHandler)(void (*)(void*, uint64_t, int, int, int, int, int), void*) = nullptr;
  uint64_t (*current)() = nullptr;
  int (*hints)(uint64_t, char*, size_t) = nullptr;
  int64_t (*choose)(uint64_t, int, int, int) = nullptr;
  int (*stop)(uint64_t) = nullptr;
  int (*switchTo)(uint64_t, int) = nullptr;
  int (*reportsTabs)() = nullptr;
  int (*setPickHandler)(void (*)(void*, uint64_t, int, int), void*) = nullptr;
  int (*pickHints)(uint64_t, char*, size_t) = nullptr;
  int (*pickOffers)(uint64_t, int) = nullptr;
  int (*pickChoose)(uint64_t, int, int, int, int) = nullptr;
};

const DisplayCaptureExports& Exports() {
  static const DisplayCaptureExports exports = [] {
    DisplayCaptureExports e;
    if (!FrameworkImage()) {
      return e;
    }
    // Patch 0053's exports, dew_….
    e.setHandler = (decltype(e.setHandler))EngineExport("display_capture_set_handler_v1");
    e.current = (decltype(e.current))EngineExport("display_capture_current_v1");
    e.hints = (decltype(e.hints))EngineExport("display_capture_hints_v1");
    e.choose = (decltype(e.choose))EngineExport("display_capture_choose_v1");
    e.stop = (decltype(e.stop))EngineExport("display_capture_stop_v1");
    e.switchTo = (decltype(e.switchTo))EngineExport("display_capture_switch_v1");
    if (!e.setHandler || !e.current || !e.hints || !e.choose || !e.stop || !e.switchTo) {
      e = DisplayCaptureExports();
      return e;
    }
    // In a later version of the patch: the rest works without it.
    e.reportsTabs = (decltype(e.reportsTabs))EngineExport("display_capture_reports_tabs_v1");
    e.setPickHandler = (decltype(e.setPickHandler))EngineExport("desktop_picker_set_handler_v1");
    e.pickHints = (decltype(e.pickHints))EngineExport("desktop_picker_hints_v1");
    e.pickOffers = (decltype(e.pickOffers))EngineExport("desktop_picker_offers_v1");
    e.pickChoose = (decltype(e.pickChoose))EngineExport("desktop_picker_choose_v1");
    if (!e.pickHints || !e.pickOffers || !e.pickChoose) {
      e.setPickHandler = nullptr;
    }
    return e;
  }();
  return exports;
}

NSDictionary<NSString*, id>* HintsJSON(int (*hints)(uint64_t, char*, size_t), uint64_t request, size_t size) {
  std::vector<char> buffer(size);
  if (hints(request, buffer.data(), buffer.size()) < 0) {
    return nil;
  }
  NSData* data = [NSData dataWithBytes:buffer.data() length:strlen(buffer.data())];
  id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
  return [json isKindOfClass:[NSDictionary class]] ? json : nil;
}

// A share started, switched (state 1) or ended (0): told to the page that runs it. An extension's capture has no page
// that runs it (capturer 0): told to the page it captures.
void OnShare(void*, uint64_t share, int capturer, int kind, int shared, int canSwitch, int state) {
  if (capturer == 0) {
    Log("extension capture %llu: page browser %d %s", (unsigned long long)share, shared, state ? "on" : "ended");
    [[[DewEngineCore current] browserForCefIdentifier:shared] onExtensionCapture:share running:state != 0];
    return;
  }
  DewBrowser* browser = [[DewEngineCore current] browserForCefIdentifier:capturer];
  Log("screen share %llu: browser %d kind=%d shared=%d switch=%d %s", (unsigned long long)share, capturer, kind, shared,
      canSwitch, state ? "on" : "ended");
  [browser onScreenShare:share kind:kind sharedBrowser:shared canSwitch:canSwitch != 0 running:state != 0];
}

}  // namespace

@interface DewDesktopPickRequest ()
- (instancetype)initWithIdentifier:(uint64_t)identifier hints:(NSDictionary<NSString*, id>*)hints;
- (void)closedByEngine;
@end

@implementation DewDesktopPickRequest {
  uint64_t _identifier;
}

- (instancetype)initWithIdentifier:(uint64_t)identifier hints:(NSDictionary<NSString*, id>*)hints {
  if ((self = [super init])) {
    _identifier = identifier;
    _hints = [hints copy];
  }
  return self;
}

- (void)dealloc {
  if (!_hasAnswered) {
    Exports().pickChoose(_identifier, 0, 0, 0, 0);
  }
}

- (BOOL)offersBrowser:(NSInteger)browser {
  return !_hasAnswered && Exports().pickOffers(_identifier, (int)browser) == 1;
}

- (BOOL)chooseKind:(NSInteger)kind page:(NSInteger)page sound:(BOOL)sound row:(NSInteger)row {
  if (_hasAnswered) {
    return NO;
  }
  _hasAnswered = YES;
  _onClose = nil;
  const int answered = Exports().pickChoose(_identifier, (int)kind, (int)page, sound ? 1 : 0, (int)row);
  if (answered < 0) {
    Exports().pickChoose(_identifier, 0, 0, 0, 0);  // not one it can be answered with: nothing picked
  }
  Log("desktop pick %llu: kind=%ld page=%ld sound=%d row=%ld -> %d", (unsigned long long)_identifier, (long)kind, (long)page,
      sound, (long)row, answered);
  return answered == 1;
}

- (void)closedByEngine {
  if (_hasAnswered) {
    return;
  }
  _hasAnswered = YES;
  Log("desktop pick %llu: ended unanswered", (unsigned long long)_identifier);
  void (^closed)(void) = _onClose;
  _onClose = nil;
  if (closed) {
    closed();
  }
}

@end

namespace {

// The picks being asked, by the engine's id; the app holds each (its card).
NSMapTable<NSNumber*, DewDesktopPickRequest*>* Picks() {
  static NSMapTable* picks = [NSMapTable strongToWeakObjectsMapTable];
  return picks;
}

// An extension asks what to record for the page `browserID` (state 1), or stopped asking (0).
void OnDesktopPick(void*, uint64_t identifier, int browserID, int state) {
  if (!state) {
    DewDesktopPickRequest* request = [Picks() objectForKey:@(identifier)];
    [Picks() removeObjectForKey:@(identifier)];
    [request closedByEngine];
    return;
  }
  DewBrowser* browser = [[DewEngineCore current] browserForCefIdentifier:browserID];
  id<DewBrowserDelegate> delegate = browser.delegate;
  // Names go up to what a manifest and a host allow, escaped.
  NSDictionary* hints = HintsJSON(Exports().pickHints, identifier, 16384);
  DewDesktopPickRequest* request = [[DewDesktopPickRequest alloc] initWithIdentifier:identifier hints:hints ?: @{}];
  if (!hints || !browser || browser.isInternal || browser.isClosed ||
      ![delegate respondsToSelector:@selector(browser:requestsDesktopPick:)]) {
    Log("desktop pick %llu on browser %d: no page to ask", (unsigned long long)identifier, browserID);
    [request chooseKind:0 page:0 sound:NO row:0];
    return;
  }
  Log("desktop pick %llu on browser %d", (unsigned long long)identifier, browserID);
  [Picks() setObject:request forKey:@(identifier)];
  [delegate browser:browser requestsDesktopPick:request];
}

}  // namespace

namespace dew {

bool DisplayCaptureSupported() {
  return Exports().setHandler != nullptr && !getenv("DEW_ENGINE_NO_SCREEN_SHARE_PICKER");
}

bool DisplayCaptureReportsTabs() {
  return DisplayCaptureSupported() && Exports().reportsTabs && Exports().reportsTabs() == 1;
}

bool DesktopPicksSupported() {
  return DisplayCaptureSupported() && Exports().setPickHandler != nullptr;
}

void InstallDisplayCaptureHandler() {
  if (!DisplayCaptureSupported()) {
    Log("screen share picker: %s; shares go through CEF (the whole first screen)",
        Exports().setHandler ? "off (DEW_ENGINE_NO_SCREEN_SHARE_PICKER)" : "no patch 0053 exports");
    return;
  }
  Exports().setHandler(&OnShare, nullptr);
  if (DesktopPicksSupported()) {
    Exports().setPickHandler(&OnDesktopPick, nullptr);
  }
  Log("screen share picker: the app picks a page, or macOS's picker a window or a screen (patch 0053)");
}

uint64_t DisplayCaptureCurrentRequest() {
  return DisplayCaptureSupported() ? Exports().current() : 0;
}

NSDictionary<NSString*, id>* DisplayCaptureHints(uint64_t request) {
  if (!request || !DisplayCaptureSupported()) {
    return nil;
  }
  return HintsJSON(Exports().hints, request, 1024);
}

int64_t DisplayCaptureChoose(uint64_t request, int kind, int pageBrowser, bool sound) {
  return DisplayCaptureSupported() ? Exports().choose(request, kind, pageBrowser, sound ? 1 : 0) : -1;
}

bool DisplayCaptureStop(uint64_t share) {
  return DisplayCaptureSupported() && Exports().stop(share) == 1;
}

bool DisplayCaptureSwitch(uint64_t share, int pageBrowser) {
  return DisplayCaptureSupported() && Exports().switchTo(share, pageBrowser) == 1;
}

}  // namespace dew
