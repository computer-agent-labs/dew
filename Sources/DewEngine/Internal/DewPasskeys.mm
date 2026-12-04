// Passkeys from a phone (QR code / caBLE) or a security key: Chromium runs the WebAuthn request, and Chromium patch 0029
// hands its dialog's steps to the app, which shows its own card over the page.
// Without the patch the renderer helper's gate keeps every WebAuthn request from Chromium: sites see no passkeys.
#import "DewInternal.h"

#include <dlfcn.h>
#include <string.h>

#include <vector>

using namespace dew;

namespace {

struct PasskeyExports {
  void (*setHandler)(bool (*open)(int, int), void (*changed)(int), void (*closed)(int, bool)) = nullptr;
  int (*state)(int dialogID, char* out, size_t outSize) = nullptr;
  bool (*action)(int dialogID, int action, int index) = nullptr;
  bool (*pin)(int dialogID, const char* pin) = nullptr;
};

const PasskeyExports& Exports() {
  static const PasskeyExports exports = [] {
    PasskeyExports e;
    void* handle = FrameworkImage();
    if (!handle) {
      return e;
    }
    e.setHandler = (void (*)(bool (*)(int, int), void (*)(int), void (*)(int, bool)))
        dew::EngineExport(handle, "webauthn_set_handler");
    e.state = (int (*)(int, char*, size_t))dew::EngineExport(handle, "webauthn_state");
    e.action = (bool (*)(int, int, int))dew::EngineExport(handle, "webauthn_action");
    e.pin = (bool (*)(int, const char*))dew::EngineExport(handle, "webauthn_pin");
    if (!e.setHandler || !e.state || !e.action || !e.pin) {
      e = PasskeyExports();
    }
    return e;
  }();
  return exports;
}

// Shown dialogs by id (weak: the app's request object is what keeps it).
NSMapTable<NSNumber*, DewPasskeyRequest*>* Requests() {
  static NSMapTable* requests = [NSMapTable strongToWeakObjectsMapTable];
  return requests;
}

constexpr int kCancel = 0;

}  // namespace

@interface DewPasskeyRequest ()
- (instancetype)initWithIdentifier:(int)identifier;
- (void)stateChanged;
- (void)closedByEngine:(BOOL)succeeded;
@end

@implementation DewPasskeyRequest {
  int _identifier;
  NSDictionary<NSString*, id>* _state;
  BOOL _closed;
  BOOL _cancelled;  // the app cancelled it: nothing more goes to the engine
  BOOL _succeeded;
  NSString* _loggedStep;
}

- (instancetype)initWithIdentifier:(int)identifier {
  if ((self = [super init])) {
    _identifier = identifier;
    _state = [self readState];
    [self logStep];
  }
  return self;
}

- (void)dealloc {
  // Dropped while open: the page's request is cancelled, not left waiting (once: not again after a Cancel).
  if (!_closed && !_cancelled) {
    Exports().action(_identifier, kCancel, 0);
  }
}

- (NSDictionary*)readState {
  const PasskeyExports& e = Exports();
  int length = e.state(_identifier, nullptr, 0);
  if (length < 0) {
    return _state ?: @{};
  }
  std::vector<char> buffer((size_t)length + 1);
  if (e.state(_identifier, buffer.data(), buffer.size()) != length) {
    return _state ?: @{};
  }
  NSData* data = [NSData dataWithBytes:buffer.data() length:(size_t)length];
  id value = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
  return [value isKindOfClass:NSDictionary.class] ? value : (_state ?: @{});
}

// The step and what it is for (never a PIN, an account name or the QR code's text).
- (void)logStep {
  NSString* step = [_state[@"step"] isKindOfClass:NSString.class] ? _state[@"step"] : @"?";
  if ([step isEqualToString:_loggedStep]) {
    return;
  }
  _loggedStep = step;
  Log("passkey dialog %d: %s (%s, step %d)", _identifier, step.UTF8String,
      [_state[@"create"] boolValue] ? "create" : "get", [_state[@"stepNumber"] intValue]);
}

- (NSDictionary<NSString*, id>*)state {
  return _state ?: @{};
}

- (BOOL)isClosed {
  return _closed;
}

- (BOOL)didSucceed {
  return _succeeded;
}

- (void)stateChanged {
  if (_closed) {
    return;
  }
  _state = [self readState];
  [self logStep];
  if (self.onChange) {
    self.onChange();
  }
}

- (void)closedByEngine:(BOOL)succeeded {
  if (_closed) {
    return;
  }
  _closed = YES;
  _succeeded = succeeded;
  Log("passkey dialog %d: closed (%s)", _identifier, succeeded ? "succeeded" : "no passkey");
  if (self.onChange) {
    self.onChange();
  }
  if (self.onClose) {
    self.onClose(succeeded);
  }
}

- (BOOL)performAction:(NSInteger)action index:(NSInteger)index {
  if (_closed || _cancelled) {
    return NO;
  }
  // The engine can close the dialog (closedByEngine:) before this returns. A Cancel given while the engine is still
  // opening the dialog runs a moment later (patch 0029); either way nothing more goes to the engine after it.
  const int identifier = _identifier;
  const BOOL done = Exports().action(identifier, (int)action, (int)index);
  if (action == kCancel && done) {
    _cancelled = YES;
  }
  Log("passkey dialog %d: action %ld%s", identifier, (long)action, done ? "" : " refused");
  return done;
}

- (BOOL)enterPIN:(NSString*)pin {
  if (_closed || _cancelled || !pin) {
    return NO;
  }
  // A copy the engine reads at once, wiped after.
  NSData* utf8 = [pin dataUsingEncoding:NSUTF8StringEncoding];
  std::vector<char> buffer(utf8.length + 1, 0);
  memcpy(buffer.data(), utf8.bytes, utf8.length);
  const BOOL done = Exports().pin(_identifier, buffer.data());
  for (volatile char* c = buffer.data(); c < buffer.data() + buffer.size(); ++c) {
    *c = 0;
  }
  Log("passkey dialog %d: PIN %s", _identifier, done ? "given" : "refused");
  return done;
}

@end

namespace {

// Chromium's dialog for the page `browserID`: the app shows it (false: the request is cancelled).
bool OnPasskeyOpen(int dialogID, int browserID) {
  DewBrowser* browser = [[DewEngineCore current] browserForCefIdentifier:browserID];
  id<DewBrowserDelegate> delegate = browser.delegate;
  if (!browser || browser.isInternal || browser.isClosed ||
      ![delegate respondsToSelector:@selector(browser:requestsPasskey:)]) {
    Log("passkey dialog %d on browser %d: no page to ask", dialogID, browserID);
    return false;
  }
  DewPasskeyRequest* request = [[DewPasskeyRequest alloc] initWithIdentifier:dialogID];
  [Requests() setObject:request forKey:@(dialogID)];
  Log("passkey dialog %d on browser %d", dialogID, browserID);
  [delegate browser:browser requestsPasskey:request];
  return true;
}

void OnPasskeyChanged(int dialogID) {
  [[Requests() objectForKey:@(dialogID)] stateChanged];
}

void OnPasskeyClosed(int dialogID, bool succeeded) {
  DewPasskeyRequest* request = [Requests() objectForKey:@(dialogID)];
  [Requests() removeObjectForKey:@(dialogID)];
  [request closedByEngine:succeeded];
}

}  // namespace

namespace dew {

// The app shows Chromium's passkey dialog: the patch is there and DEW_ENGINE_NO_PASSKEY_DIALOG isn't set.
bool PasskeyDialogSupported() {
  return Exports().setHandler != nullptr && !getenv("DEW_ENGINE_NO_PASSKEY_DIALOG");
}

// Chromium patch 0069: Chromium doesn't ask macOS whether it's set up for passkeys while the system passkey sheet is
// off (no browser passkey entitlement). Nothing to turn on; the self-tests read it.
bool SystemPasskeyCheckGateExported() {
  static const bool exported = dew::EngineExport("system_passkey_check_gate_v1") != nullptr;
  return exported;
}

void PreparePasskeyDialog() {
  if (!PasskeyDialogSupported()) {
    // The renderer helper's gate keeps every WebAuthn flow from Chromium's own UI.
    unsetenv("DEW_ENGINE_PASSKEY_DIALOG");
    Log("passkey dialog: %s; WebAuthn requests stop in the page",
        Exports().setHandler ? "off (DEW_ENGINE_NO_PASSKEY_DIALOG)" : "no patch 0029 exports");
    return;
  }
  setenv("DEW_ENGINE_PASSKEY_DIALOG", "1", 1);
  Log("passkey dialog: modal sign-ins and creates go to Chromium, whose steps the app shows (patch 0029)");
}

void InstallPasskeyDialogHandler() {
  const PasskeyExports& e = Exports();
  if (!PasskeyDialogSupported()) {
    return;
  }
  e.setHandler(&OnPasskeyOpen, &OnPasskeyChanged, &OnPasskeyClosed);
  Log("passkey dialog: the app shows phone and security key steps (patch 0029)");
}

}  // namespace dew
