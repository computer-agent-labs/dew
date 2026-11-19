// Confirmations Chrome makes for an extension on its own.
//
// With Chromium patch 0032 ("Chromium asks Dew" at the end of this file) Chrome makes none of these
// dialogs and asks Dew instead; what follows here is for an engine without it.
//
// An extension's `chrome.permissions.request` (ExtensionInstallPrompt PERMISSIONS_PROMPT, "Allow" / "Deny") and
// `chrome.management.uninstallSelf({showConfirmDialog: true})` (ExtensionUninstallDialog, "Remove" / "Cancel") open a
// Chrome Views dialog. From a popup in Dew's window it's a sheet of the popup's ghost, shown at alpha 1 (E2E); from one
// in no window (self-test `extpermissions`) it has no parent: the permissions one was never shown (the extension's call
// waited forever), the uninstall one sometimes was, at alpha 1. The engine watches new
// Views windows, recognizes these by their buttons (accessibility tree), keeps them off screen and hands the app a
// request (DewEngineDelegate `engine:extensionPrompt:`). The user's answer presses the matching button: the dialog is
// ordered in nearly transparent first, as Chrome ignores presses on a dialog never shown or shown less than a
// double-click interval ago (InputEventActivationProtector). A taken dialog is held (DewHoldExtensionPrompt: click-through,
// at most alpha 0.02, never key) and Chrome's attempts to show it are refused until it's answered. Dialogs the engine
// answers itself (acceptChromeDialogWithin: — sheets of an internal page's ghost) are left alone; while one of its
// acceptors is still searching, a new window is looked at again later, and acceptors never pick an extension's own.
#import "DewInternal.h"

#import <objc/runtime.h>

#include <dlfcn.h>

#include "DewExtensionPromptMatch.h"

using namespace dew;

// Taken and not answered yet: Chrome's attempts to show it (or make it key) are refused; only the answer orders it in.
static const void* kPromptPendingKey = &kPromptPendingKey;

// Chromium's AX objects implement only part of NSAccessibility; the legacy attribute API is the common ground.
static id PromptAX(id node, NSString* attribute) {
  @try {
    if ([node respondsToSelector:@selector(accessibilityAttributeValue:)]) {
      return [node accessibilityAttributeValue:attribute];
    }
  } @catch (NSException*) {
  }
  return nil;
}

static NSString* PromptAXString(id node, NSString* attribute) {
  id v = PromptAX(node, attribute);
  return [v isKindOfClass:NSString.class] && [v length] ? v : nil;
}

/// Buttons (title → node) and static texts of a Views window, in tree order; `others`: texts of other roles ("role:text").
static void PromptAXScan(NSWindow* w, NSMutableDictionary<NSString*, id>* buttons, NSMutableArray<NSString*>* texts,
                         NSMutableArray<NSString*>* others = nil) {
  NSMutableArray* stack = [NSMutableArray arrayWithObject:w];
  NSUInteger visited = 0;
  while (stack.count && visited < 2000) {
    id node = stack.firstObject;
    [stack removeObjectAtIndex:0];
    visited++;
    NSString* role = node == w ? nil : PromptAXString(node, NSAccessibilityRoleAttribute);
    NSString* text = PromptAXString(node, NSAccessibilityTitleAttribute) ?: PromptAXString(node, NSAccessibilityValueAttribute)
                         ?: PromptAXString(node, NSAccessibilityDescriptionAttribute);
    if ([role isEqualToString:NSAccessibilityButtonRole] && text) {
      buttons[text] = node;
    } else if ([role isEqualToString:NSAccessibilityStaticTextRole] && text) {
      [texts addObject:text];
    } else if (text && others) {
      [others addObject:[NSString stringWithFormat:@"%@:%@", role ?: @"window", text]];
    }
    id children = PromptAX(node, NSAccessibilityChildrenAttribute);
    if ([children isKindOfClass:NSArray.class]) {
      [stack addObjectsFromArray:children];
    }
  }
}

static NSString* QuotedName(NSString* s) {
  NSRange open = [s rangeOfString:@"\""];
  NSRange close = [s rangeOfString:@"\"" options:NSBackwardsSearch];
  if (open.location == NSNotFound || close.location == NSNotFound || close.location <= open.location + 1) {
    return nil;
  }
  return [s substringWithRange:NSMakeRange(open.location + 1, close.location - open.location - 1)];
}

@interface DewExtensionPrompt ()
- (instancetype)initWithKind:(DewExtensionPromptKind)kind
                        name:(NSString*)name
                 extensionID:(NSString* _Nullable)extensionID
                       lines:(NSArray<NSString*>*)lines
                      dialog:(NSWindow*)dialog;
/// Asked by Chromium itself (patch 0032): the answer goes straight to Chrome; there is no dialog.
- (instancetype)initWithKind:(DewExtensionPromptKind)kind
                        name:(NSString*)name
                 extensionID:(NSString* _Nullable)extensionID
                       lines:(NSArray<NSString*>*)lines
                chromePrompt:(DewChromeExtensionPrompt*)chromePrompt;
- (void)watchDialog;
@end

@implementation DewExtensionPrompt {
  __weak NSWindow* _dialog;
  DewChromeExtensionPrompt* _chromePrompt;
  BOOL _ended;
}

- (instancetype)initWithKind:(DewExtensionPromptKind)kind
                        name:(NSString*)name
                 extensionID:(NSString*)extensionID
                       lines:(NSArray<NSString*>*)lines
                chromePrompt:(DewChromeExtensionPrompt*)chromePrompt {
  if ((self = [self initWithKind:kind name:name extensionID:extensionID lines:lines dialog:nil])) {
    _chromePrompt = chromePrompt;
    __weak DewExtensionPrompt* weakSelf = self;
    chromePrompt.withdrawnHandler = ^{
      DewExtensionPrompt* s = weakSelf;
      if (!s || s->_hasResponded || s->_ended) {
        return;
      }
      s->_ended = YES;
      if (s.endedHandler) {
        s.endedHandler();
      }
    };
  }
  return self;
}

- (instancetype)initWithKind:(DewExtensionPromptKind)kind
                        name:(NSString*)name
                 extensionID:(NSString*)extensionID
                       lines:(NSArray<NSString*>*)lines
                      dialog:(NSWindow*)dialog {
  if ((self = [super init])) {
    _kind = kind;
    _extensionName = [name copy];
    _extensionID = [extensionID copy];
    _lines = [lines copy];
    _dialog = dialog;
  }
  return self;
}

/// Chrome's dialog closed unanswered (the extension's page went away): the app's prompt goes too.
- (void)watchDialog {
  __weak DewExtensionPrompt* weakSelf = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 500 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
    DewExtensionPrompt* s = weakSelf;
    if (!s || s->_hasResponded || s->_ended) {
      return;
    }
    NSWindow* w = s->_dialog;
    if (!w || ![NSApp.windows containsObject:w] || !w.contentView) {
      s->_ended = YES;
      Log("extension prompt for %s: Chrome's dialog closed unanswered", s->_extensionName.UTF8String);
      if (s.endedHandler) {
        s.endedHandler();
      }
      return;
    }
    [s watchDialog];
  });
}

- (void)respondAllow:(BOOL)allow {
  if (_hasResponded || _ended) {
    return;
  }
  _hasResponded = YES;
  if (_chromePrompt) {
    [_chromePrompt answer:allow];
    return;
  }
  NSWindow* dialog = _dialog;
  if (!dialog) {
    return;
  }
  NSString* title = _kind == DewExtensionPromptKindPermissions ? (allow ? @"Allow" : @"Deny") : (allow ? @"Remove" : @"Cancel");
  // Shown (nearly transparent, click-through, never key: DewHoldExtensionPrompt) so Chrome takes the press; pressed once
  // its activation protector's interval has passed, again until the dialog is gone.
  objc_setAssociatedObject(dialog, kPromptPendingKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  DewHoldExtensionPrompt(dialog);
  if (!dialog.isVisible) {
    [dialog orderFront:nil];
  }
  const NSTimeInterval cooldown = MAX(0.5, NSEvent.doubleClickInterval) + 0.15;
  NSString* name = _extensionName;
  __block int presses = 0;
  __block void (^press)(void);
  __weak NSWindow* weakDialog = dialog;
  press = ^{
    NSWindow* w = weakDialog;
    if (!w || !w.isVisible || presses >= 6) {
      Log("extension prompt for %s: %s %s after %d press(es)", name.UTF8String, title.UTF8String,
          w && w.isVisible ? "NOT taken" : "taken", presses);
      if (w && w.isVisible) {
        [w close];  // Chrome's dialog never shows: it goes, its callback answers "cancelled"
      }
      press = nil;
      return;
    }
    NSMutableDictionary<NSString*, id>* buttons = [NSMutableDictionary dictionary];
    PromptAXScan(w, buttons, [NSMutableArray array]);
    id button = buttons[title];
    Log("extension prompt for %s: press %d of %s (visible=%d alpha=%.2f key=%d)", name.UTF8String, presses + 1, title.UTF8String,
        w.isVisible, w.alphaValue, w.isKeyWindow);
    @try {
      if (button && [button respondsToSelector:@selector(accessibilityPerformAction:)]) {
        [button accessibilityPerformAction:NSAccessibilityPressAction];
      }
    } @catch (NSException*) {
    }
    presses++;
    void (^next)(void) = press;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(cooldown * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      if (next) {
        next();
      }
    });
  };
  void (^first)(void) = press;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(cooldown * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    first();
  });
}

- (void)dealloc {
  // The app dropped it unanswered: the extension hears "no", as when its user cancels.
  if (_chromePrompt) {
    if (!_hasResponded && !_ended) {
      [_chromePrompt answer:NO];
    }
    return;
  }
  if (!_hasResponded && !_ended && _dialog) {
    NSWindow* dialog = _dialog;
    DewExtensionPromptKind kind = _kind;
    NSString* name = _extensionName;
    dispatch_async(dispatch_get_main_queue(), ^{
      DewExtensionPrompt* fallback = [[DewExtensionPrompt alloc] initWithKind:kind name:name extensionID:nil lines:@[] dialog:dialog];
      [fallback respondAllow:NO];
    });
  }
}
@end

/// A window showing a page (Document Picture-in-Picture, a Chrome browser window): never read through accessibility, which
/// would turn on the page's accessibility tree in its renderer.
static BOOL HostsWebContents(NSView* view, int depth = 0) {
  if (!view || depth > 12) {
    return NO;
  }
  NSString* name = NSStringFromClass(view.class);
  if ([name containsString:@"WebContentsView"] || [name containsString:@"RenderWidgetHostView"]) {
    return YES;
  }
  for (NSView* sub in view.subviews) {
    if (HostsWebContents(sub, depth + 1)) {
      return YES;
    }
  }
  return NO;
}

static __weak DewEngineCore* g_promptEngine;

// Chrome Views windows made that could be a dialog (exactly Chrome's class, no ghost, no page in it), counted 50 ms
// after each is made: with patch 0032 an extension install, re-enable or removal makes none (self-tests).
static NSInteger g_viewsDialogWindowsMade = 0;
static BOOL g_viewsDialogWatcherInstalled = NO;

NSInteger DewViewsDialogWindowsMade(void) {
  return g_viewsDialogWindowsMade;
}

BOOL DewViewsDialogWatcherInstalled(void) {
  return g_viewsDialogWatcherInstalled;
}

/// A window Chrome's own confirmations can be: exactly Chrome's Views dialog class, no ghost, no page in it.
static BOOL MayBePrompt(NSWindow* w) {
  return w && [NSStringFromClass(w.class) isEqualToString:@"NativeWidgetMacNSWindow"] && ![DewEngineCore isGhostWindow:w] &&
         !HostsWebContents(w.contentView);
}

/// Attached to a window whose dialogs are never an extension's own: one of the engine's internal pages (its management
/// and store pages, whose confirmations its acceptor answers) or a Chrome window that isn't a page's (a bubble). An
/// extension's comes on nothing, on Dew's window, or on its page's ghost (a popup in Dew's window: measured in E2E as a
/// sheet of the popup's ghost, shown at alpha 1).
static BOOL AttachedToChromeWindow(NSWindow* w, NSWindow* attaching = nil) {
  NSWindow* parent = attaching ?: w.sheetParent ?: w.parentWindow;
  if (!parent) {
    return NO;
  }
  if ([DewEngineCore isGhostWindow:parent]) {
    return DewIsInternalPageWindow(parent);
  }
  return [NSStringFromClass(parent.class) containsString:@"NativeWidgetMacNSWindow"];
}

/// Its kind when `w` is an extension's own confirmation: not on a Chrome window (Chrome's for a page are sheets of it) and
/// the buttons of PERMISSIONS_PROMPT (Allow / Deny) or of the uninstall dialog (Remove / Cancel under Remove "<name>"?).
static BOOL ClassifyPrompt(NSWindow* w, DewExtensionPromptKind* kind, NSMutableArray<NSString*>* texts, NSMutableArray<NSString*>* others,
                           NSWindow* attaching = nil) {
  if (AttachedToChromeWindow(w, attaching)) {
    return NO;
  }
  NSMutableDictionary<NSString*, id>* buttons = [NSMutableDictionary dictionary];
  PromptAXScan(w, buttons, texts, others);
  if (buttons[@"Allow"] && buttons[@"Deny"]) {
    *kind = DewExtensionPromptKindPermissions;
    return YES;
  }
  if (buttons[@"Remove"] && buttons[@"Cancel"] && texts.count && [texts.firstObject hasPrefix:@"Remove \""]) {
    *kind = DewExtensionPromptKindRemoval;
    return YES;
  }
  return NO;
}

BOOL DewLooksLikeExtensionPrompt(NSWindow* w) {
  if (DewIsHeldExtensionPrompt(w)) {
    return YES;
  }
  DewExtensionPromptKind kind;
  return MayBePrompt(w) && ClassifyPrompt(w, &kind, [NSMutableArray array], nil);
}

/// Looks at a new Views window until its contents are known (`attempt` -1: once, as Chrome shows it or attaches it to
/// `attaching`): an extension's own confirmation goes to the app. YES when it was one (kept off screen).
static BOOL InspectWindow(NSWindow* w, int attempt, NSWindow* attaching = nil) {
  if (!w || DewIsHeldExtensionPrompt(w)) {
    return NO;
  }
  DewEngineCore* engine = g_promptEngine;
  if (!engine || engine.isQuitting || engine.isShutDown || !MayBePrompt(w)) {
    return NO;
  }
  // Shown, or being attached (its parent known): told apart by where it is. Only the look 50 ms after it's made can come
  // before a sheet is attached to its page: while an acceptor of the engine's own waits for its dialog (an uninstall
  // from the management page looks like an extension's own) that look waits, up to 25 s (an acceptor waits ≤ 20 s);
  // the attach and show hooks decide meanwhile.
  const BOOL acceptorSearching = attempt >= 0 && DewDialogAcceptorsSearching() > 0;
  DewExtensionPromptKind kind = DewExtensionPromptKindPermissions;
  NSMutableArray<NSString*>* texts = [NSMutableArray array];
  NSMutableArray<NSString*>* others = [NSMutableArray array];
  if (acceptorSearching || !ClassifyPrompt(w, &kind, texts, others, attaching)) {
    if (!AttachedToChromeWindow(w) && attempt >= 0 && attempt < (acceptorSearching ? 250 : 30)) {
      __weak NSWindow* weak = w;
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        (void)InspectWindow(weak, attempt + 1);
      });
    }
    return NO;
  }
  objc_setAssociatedObject(w, kPromptPendingKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  const BOOL wasVisible = w.isVisible;
  const CGFloat wasAlpha = w.alphaValue;
  // Never on screen until it's answered (and then nearly invisible and click-through), whatever Chrome does meanwhile.
  DewHoldExtensionPrompt(w);
  w.alphaValue = 0;
  if (w.isVisible) {
    [w orderOut:nil];
  }
  // The extension's name: quoted in the window's title (permissions: "<name>" has requested additional permissions.) or
  // in the first line (removal: Remove "<name>"?).
  NSString* name = QuotedName(w.title ?: @"") ?: QuotedName(texts.firstObject ?: @"");
  for (NSString* t in others) {
    name = name ?: QuotedName(t);
  }
  NSString* extensionID = nil;
  for (DewExtensionInfo* e in engine.installedExtensions) {
    if (name && [e.name isEqualToString:name]) {
      extensionID = e.identifier;
      break;
    }
  }
  if (!name) {
    // Not in the dialog: the extension whose page is open, when only one extension's is (its popup asked).
    NSMutableSet<NSString*>* open = [NSMutableSet set];
    for (DewBrowser* b in engine.allBrowsers) {
      if (!b.isClosed && [b.url.scheme isEqualToString:@"chrome-extension"] && b.url.host.length) {
        [open addObject:b.url.host];
      }
    }
    if (open.count == 1) {
      extensionID = open.anyObject;
      for (DewExtensionInfo* e in engine.installedExtensions) {
        if ([e.identifier isEqualToString:extensionID]) {
          name = e.name;
        }
      }
    }
  }
  name = name ?: @"An extension";
  NSMutableArray<NSString*>* lines = [NSMutableArray array];
  for (NSString* t in texts) {
    // The title and the list's heading ("It could:") aren't lines of their own.
    if ([t hasPrefix:@"Remove \""] || [t hasSuffix:@":"] || [t isEqualToString:w.title]) {
      continue;
    }
    [lines addObject:t];
  }
  Log("extension prompt (%s) for %s (%s): %lu line(s), Chrome's dialog kept off screen (it was visible=%d alpha=%.2f, "
      "title \"%s\", %lu texts, %d attempt(s))",
      kind == DewExtensionPromptKindPermissions ? "permissions.request" : "removal", name.UTF8String,
      extensionID.UTF8String ?: "not listed", (unsigned long)lines.count, wasVisible, wasAlpha, w.title.UTF8String ?: "",
      (unsigned long)texts.count, attempt);
  if (others.count) {
    Log("extension prompt: other texts %s", [others componentsJoinedByString:@" | "].UTF8String);
  }
  DewExtensionPrompt* prompt = [[DewExtensionPrompt alloc] initWithKind:kind name:name extensionID:extensionID lines:lines dialog:w];
  [prompt watchDialog];
  // Out of Chrome's show call (this may run inside it).
  dispatch_async(dispatch_get_main_queue(), ^{
    if ([engine.delegate respondsToSelector:@selector(engine:extensionPrompt:)]) {
      [engine.delegate engine:engine extensionPrompt:prompt];
    } else {
      [prompt respondAllow:NO];
    }
  });
  return YES;
}

BOOL DewTakeExtensionPromptAttaching(NSWindow* window, NSWindow* parent) {
  if (!g_promptEngine || !window || window.isVisible || [objc_getAssociatedObject(window, kPromptPendingKey) boolValue]) {
    return NO;
  }
  return InspectWindow(window, -1, parent);
}

BOOL DewTakeExtensionPromptBeforeShow(NSWindow* window) {
  if (!g_promptEngine || !window) {
    return NO;
  }
  if ([objc_getAssociatedObject(window, kPromptPendingKey) boolValue]) {
    return YES;  // taken, not answered yet: Chrome doesn't show it
  }
  if (window.isVisible) {
    return NO;
  }
  return InspectWindow(window, -1);
}

static void DewInstallChromePromptHandler(void);

void DewInstallExtensionPromptWatcher(DewEngineCore* engine) {
  g_promptEngine = engine;
  DewInstallChromePromptHandler();
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    Class cls = NSClassFromString(@"NativeWidgetMacNSWindow");
    SEL sel = @selector(initWithContentRect:styleMask:backing:defer:);
    Method m = cls ? class_getInstanceMethod(cls, sel) : nullptr;
    if (!m) {
      Log("extension prompts: NativeWidgetMacNSWindow not found; extensions' own confirmations stay Chrome's");
      return;
    }
    IMP original = method_getImplementation(m);
    IMP replacement = imp_implementationWithBlock(^id(NSWindow* self, NSRect rect, NSWindowStyleMask style, NSBackingStoreType backing, BOOL defer) {
      NSWindow* w = ((id(*)(id, SEL, NSRect, NSWindowStyleMask, NSBackingStoreType, BOOL))original)(self, sel, rect, style, backing, defer);
      if (w) {
        __weak NSWindow* weak = w;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
          if (MayBePrompt(weak)) {
            g_viewsDialogWindowsMade++;
          }
          (void)InspectWindow(weak, 0);
        });
      }
      return w;
    });
    // Inherited from NSWindow: added to the Views class only.
    if (!class_addMethod(cls, sel, replacement, method_getTypeEncoding(m))) {
      method_setImplementation(m, replacement);
    }
    g_viewsDialogWatcherInstalled = YES;
  });
}

// MARK: - Chromium asks Dew (patch 0032)
//
// With patch 0032 Chromium makes none of its extension confirmation dialogs (install, re-enable with new permissions,
// an extension's permissions.request, removal): it hands each prompt here, with what its dialog would have said, and
// Dew's answer is Chrome's. Nothing is held, found or pressed. Dew's own internal pages get a yes at once, and only for
// the prompt Dew expected (DewExpectChromeExtensionPrompt); every other prompt goes to the person. Without the patch the
// watcher above and the acceptor (DewBrowser) handle Chrome's dialogs as before.

namespace {

struct ChromePromptExports {
  void (*setHandler)(bool (*ask)(int, int, const char*), void (*withdrawn)(int)) = nullptr;
  bool (*answer)(int promptID, int answer) = nullptr;
};

const ChromePromptExports& ChromeExports() {
  static const ChromePromptExports exports = [] {
    ChromePromptExports e;
    void* handle = FrameworkImage();
    if (!handle || !dlsym(handle, "dew_extension_prompts_v1")) {
      return e;
    }
    e.setHandler = (void (*)(bool (*)(int, int, const char*), void (*)(int)))dlsym(handle, "dew_extension_prompts_set_handler");
    e.answer = (bool (*)(int, int))dlsym(handle, "dew_extension_prompts_answer");
    if (!e.setHandler || !e.answer) {
      e = ChromePromptExports();
    }
    return e;
  }();
  return exports;
}

BOOL g_chromeAsks = NO;

// Asked and not answered or withdrawn yet, by id.
NSMutableDictionary<NSNumber*, DewChromeExtensionPrompt*>* LiveChromePrompts() {
  static NSMutableDictionary* prompts = [NSMutableDictionary dictionary];
  return prompts;
}

NSString* StandardPath(NSString* path) {
  return path.length ? path.stringByResolvingSymlinksInPath.stringByStandardizingPath : nil;
}

}  // namespace

@interface DewChromeExtensionPrompt ()
- (instancetype)initWithID:(int)promptID browserID:(int)browserID info:(NSDictionary*)info;
- (void)chromeWithdrew;
@end

@implementation DewChromeExtensionPrompt

- (instancetype)initWithID:(int)promptID browserID:(int)browserID info:(NSDictionary*)info {
  if ((self = [super init])) {
    NSString* (^text)(NSString*) = ^NSString*(NSString* key) {
      return [info[key] isKindOfClass:NSString.class] ? info[key] : nil;
    };
    _promptID = promptID;
    _browserID = browserID;
    _kind = text(@"kind") ?: @"other";
    _extensionID = text(@"extensionId") ?: @"";
    _name = text(@"name").length ? text(@"name") : (_extensionID.length ? _extensionID : @"An extension");
    NSMutableArray<NSString*>* lines = [NSMutableArray array];
    for (id line in [info[@"permissions"] isKindOfClass:NSArray.class] ? info[@"permissions"] : @[]) {
      if ([line isKindOfClass:NSString.class] && [line length]) {
        [lines addObject:line];
      }
    }
    _lines = [lines copy];
    _triggeringExtensionID = text(@"triggeringExtensionId");
    _triggeringExtensionName = text(@"triggeringExtensionName");
    _profilePath = text(@"profilePath");
  }
  return self;
}

- (void)finishWith:(int)value {
  if (_done) {
    return;
  }
  _done = YES;
  [LiveChromePrompts() removeObjectForKey:@(_promptID)];
  _withdrawnHandler = nil;
  const ChromePromptExports& e = ChromeExports();
  const bool sent = e.answer && e.answer(_promptID, value);
  Log("extension prompt %d (%s, %s): answered %d%s", _promptID, _kind.UTF8String, _extensionID.UTF8String, value,
      sent ? "" : " (Chrome no longer waiting)");
}

- (void)answer:(BOOL)yes {
  [self finishWith:yes ? 1 : 0];
}

- (void)abort {
  [self finishWith:-1];
}

- (void)chromeWithdrew {
  if (_done) {
    return;
  }
  _done = YES;
  [LiveChromePrompts() removeObjectForKey:@(_promptID)];
  Log("extension prompt %d (%s, %s): withdrawn by Chrome", _promptID, _kind.UTF8String, _extensionID.UTF8String);
  void (^handler)(void) = _withdrawnHandler;
  _withdrawnHandler = nil;
  if (handler) {
    // Chrome withdraws from inside its dialog's Close() or destructor: Dew's prompt goes (and the next queued one
    // shows) on a later turn, out of Chrome's call.
    dispatch_async(dispatch_get_main_queue(), handler);
  }
}

@end

// Dew's own decisions, waiting for Chrome's prompt.
@interface DewExpectedChromePrompt : NSObject
@property(nonatomic, weak) DewBrowser* page;
@property(nonatomic, copy) NSString* kind;
@property(nonatomic, copy) NSString* extensionID;
@property(nonatomic, copy) NSString* profilePath;
@property(nonatomic) NSTimeInterval until;
@end

@implementation DewExpectedChromePrompt
@end

static NSMutableArray<DewExpectedChromePrompt*>* ExpectedChromePrompts() {
  static NSMutableArray* expected = [NSMutableArray array];
  return expected;
}

BOOL DewEngineAsksExtensionPrompts(void) {
  return g_chromeAsks;
}

void DewExpectChromeExtensionPrompt(DewBrowser* page, NSString* kind, NSString* extensionID, NSTimeInterval seconds) {
  if (!g_chromeAsks || !page || !kind.length || (extensionID && extensionID.length != 32)) {
    return;
  }
  DewExpectedChromePrompt* e = [DewExpectedChromePrompt new];
  e.page = page;
  e.kind = kind;
  e.extensionID = extensionID;
  e.profilePath = StandardPath(page.requestContextPath);
  e.until = NSProcessInfo.processInfo.systemUptime + seconds;
  [ExpectedChromePrompts() addObject:e];
}

static std::string StdString(NSString* s) {
  return s.length ? std::string(s.UTF8String) : std::string();
}

/// The expectation `prompt` fulfils (taken out), if any (dew::extprompts::FitOf); expired ones go.
static DewExpectedChromePrompt* TakeExpectation(DewChromeExtensionPrompt* prompt) {
  NSMutableArray<DewExpectedChromePrompt*>* expected = ExpectedChromePrompts();
  const double now = NSProcessInfo.processInfo.systemUptime;
  dew::extprompts::Prompt asked;
  asked.kind = StdString(prompt.kind);
  asked.extension_id = StdString(prompt.extensionID);
  asked.browser_id = prompt.browserID;
  asked.profile_path = StdString(StandardPath(prompt.profilePath));
  asked.triggering_extension_id = StdString(prompt.triggeringExtensionID);
  for (DewExpectedChromePrompt* e in [expected copy]) {
    DewBrowser* page = e.page;
    dew::extprompts::Expectation waiting;
    waiting.kind = StdString(e.kind);
    waiting.extension_id = StdString(e.extensionID);
    waiting.page_browser_id = page ? (int)page.cefIdentifier : 0;
    waiting.page_live = page && !page.isClosed;
    waiting.page_internal = page.isInternal;
    waiting.profile_path = StdString(e.profilePath);
    waiting.until = e.until;
    switch (dew::extprompts::FitOf(waiting, asked, now)) {
      case dew::extprompts::Fit::kDrop:
        [expected removeObject:e];
        break;
      case dew::extprompts::Fit::kSkip:
        break;
      case dew::extprompts::Fit::kMatch:
        [expected removeObject:e];
        return e;
    }
  }
  return nil;
}

/// Who answers `prompt`: the page's store install flow, or the person in Dew's prompts.
static void RouteChromePrompt(DewChromeExtensionPrompt* prompt) {
  DewEngineCore* engine = g_promptEngine;
  if (prompt.done) {
    return;
  }
  DewBrowser* page = engine && prompt.browserID ? [engine browserForCefIdentifier:prompt.browserID] : nil;
  const dew::extprompts::Route route = dew::extprompts::RouteOf(StdString(prompt.kind), page && !page.isClosed,
                                                              page.isInternal,
                                                              !engine || engine.isQuitting || engine.isShutDown);
  if (route == dew::extprompts::Route::kAbort) {
    [prompt abort];
    return;
  }
  if (route == dew::extprompts::Route::kDecline) {
    // Dew's own hidden page asked for something Dew didn't expect: nobody may say yes for it.
    Log("extension prompt %d (%s, %s): from an internal page, not expected: no", prompt.promptID, prompt.kind.UTF8String,
        prompt.extensionID.UTF8String);
    [prompt answer:NO];
    return;
  }
  if (route == dew::extprompts::Route::kPermissionPrompt || route == dew::extprompts::Route::kRemovalPrompt) {
    const BOOL removal = route == dew::extprompts::Route::kRemovalPrompt;
    NSArray<NSString*>* lines = prompt.lines;
    if (removal && prompt.triggeringExtensionName.length) {
      lines = @[ [NSString stringWithFormat:@"Asked by %@", prompt.triggeringExtensionName] ];
    }
    DewExtensionPrompt* p = [[DewExtensionPrompt alloc] initWithKind:removal ? DewExtensionPromptKindRemoval : DewExtensionPromptKindPermissions
                                                              name:prompt.name
                                                       extensionID:prompt.extensionID.length ? prompt.extensionID : nil
                                                             lines:lines
                                                      chromePrompt:prompt];
    if ([engine.delegate respondsToSelector:@selector(engine:extensionPrompt:)]) {
      [engine.delegate engine:engine extensionPrompt:p];
    } else {
      [p respondAllow:NO];
    }
    return;
  }
  // An install ("install", or "external", "repair", "other").
  if (route == dew::extprompts::Route::kPageInstall) {
    [page chromeAsksInstall:prompt];
    return;
  }
  DewExtensionInstallRequest* request = [[DewExtensionInstallRequest alloc] initWithID:prompt.extensionID
                                                                                name:prompt.name
                                                                                icon:nil
                                                                         permissions:prompt.lines
                                                                             handler:^(BOOL install) {
                                                                               [prompt answer:install];
                                                                             }];
  request.finalConfirmation = YES;
  [engine.delegate engine:engine extensionInstallRequest:request];
}

static bool AskChromePrompt(int promptID, int browserID, const char* json) {
  DewEngineCore* engine = g_promptEngine;
  if (!engine || engine.isQuitting || engine.isShutDown || !json) {
    return false;
  }
  NSData* data = [NSData dataWithBytes:json length:strlen(json)];
  id info = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
  DewChromeExtensionPrompt* prompt = [[DewChromeExtensionPrompt alloc] initWithID:promptID
                                                                      browserID:browserID
                                                                           info:[info isKindOfClass:NSDictionary.class] ? info : @{}];
  LiveChromePrompts()[@(promptID)] = prompt;
  Log("extension prompt %d (%s) for %s from Chrome (browser %d, %lu line(s)); no Chrome dialog", promptID,
      prompt.kind.UTF8String, prompt.extensionID.UTF8String, browserID, (unsigned long)prompt.lines.count);
  if (TakeExpectation(prompt)) {
    Log("extension prompt %d: Dew's own decision (internal page)", promptID);
    [prompt answer:YES];  // Chrome posts the answer: safe inside its call
    return true;
  }
  // Out of Chrome's call.
  dispatch_async(dispatch_get_main_queue(), ^{
    RouteChromePrompt(prompt);
  });
  return true;
}

static void ChromeWithdrewPrompt(int promptID) {
  [LiveChromePrompts()[@(promptID)] chromeWithdrew];
}

void DewEndChromeExtensionPromptsOfBrowser(NSInteger cefIdentifier) {
  if (!cefIdentifier) {
    return;
  }
  for (DewChromeExtensionPrompt* prompt in LiveChromePrompts().allValues) {
    if (prompt.browserID == cefIdentifier) {
      void (^handler)(void) = prompt.withdrawnHandler;
      prompt.withdrawnHandler = nil;
      [prompt abort];
      if (handler) {
        handler();
      }
    }
  }
}

void DewEndAllChromeExtensionPrompts(void) {
  NSArray<DewChromeExtensionPrompt*>* live = LiveChromePrompts().allValues;
  if (live.count) {
    Log("extension prompts: quitting; %lu asked by Chrome aborted", (unsigned long)live.count);
  }
  for (DewChromeExtensionPrompt* prompt in live) {
    void (^handler)(void) = prompt.withdrawnHandler;
    prompt.withdrawnHandler = nil;
    [prompt abort];
    if (handler) {
      handler();
    }
  }
}

static void DewInstallChromePromptHandler(void) {
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    const ChromePromptExports& e = ChromeExports();
    if (!e.setHandler) {
      Log("extension prompts: engine without patch 0032; Chrome's dialogs are answered by the acceptor");
      return;
    }
    e.setHandler(&AskChromePrompt, &ChromeWithdrewPrompt);
    g_chromeAsks = YES;
    Log("extension prompts: Chrome asks Dew (patch 0032); none of its extension dialogs is made");
  });
}
