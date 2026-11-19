// DewBrowser: one Chrome-style CEF browser hosted in a Dew NSView ("ghost-window reparenting").
//
// Chromium only supports Chrome-style browsers (full extension semantics) inside Views windows on macOS.
// Each DewBrowser therefore owns a frameless CefWindow ("ghost") hosting a CefBrowserView. Right after
// creation the two NSViews that make up the page -- ViewsCompositorSuperview (the CALayer tree the ghost's
// ui::Compositor draws into) and WebContentsViewCocoa (input, focus, accessibility, visibility) -- are moved
// into `hostView`, which the app embeds anywhere in its own windows.
//
// The ghost is kept alive but invisible: alpha 0, ignores mouse events, can never become key/main,
// excluded from window cycling and Mission Control. While the browser is shown it is a child window of the
// host view's window (so moves, Spaces and minimisation follow automatically) and its frame tracks the host
// view's screen rect (so Chromium's own bubbles, select popups and window.screenX are positioned correctly).
// While hidden it is ordered out, which suspends its compositor.
#import "DewInternal.h"
#import <ImageIO/ImageIO.h>
#include <cmath>
#import "DewClient.h"
#import "DewPersonInput.h"
#import "DewPumpActivity.h"
#import "DewScrollInput.h"
#include "DewExtensionPromptMatch.h"
#include "DewTopSampleBackoff.h"
#include <dlfcn.h>
#include <libproc.h>
#include <signal.h>

#import <objc/message.h>
#import <objc/runtime.h>

#include "include/cef_parser.h"
#include "include/wrapper/cef_helpers.h"

#include <mutex>

using namespace dew;

// A width change must have settled this long before the page top is captured (window drags, split-screen and sidebar
// animations), and a settled change is measured once more.
static constexpr double kTopSampleWidthSettle = 0.5;
// A finished capture is used only once the document has reported no scroll away from its top for this long after it:
// the compositor can scroll the surface a little before the page's scroll event reaches the engine.
static constexpr double kTopSampleScrollGrace = 0.12;
// Native scroll input (wheel, trackpad gesture, momentum) must have been quiet this long: a fling into the page's top
// rubber-bands for a moment after the page already reports offset 0, showing its background above it.
static constexpr double kTopSampleInputSettle = 0.5;
// A gesture or momentum whose end never arrived stops counting as active after this long.
static constexpr double kTopSampleInputStale = 1.5;
// An accepted measurement is reused (no capture on getting back to the top, showing the page again) for this long when
// the page's top has nothing that can change its pixels without changing its styles; then it is verified once.
static constexpr double kTopSampleReuseFor = 60;
// A top that can (images, video, canvas, animations): verified this often while the page is shown at its top.
static constexpr double kTopSampleDynamicRefresh = 5;
// Measurement only: DEW_ENGINE_NO_TOP_SAMPLE=1 takes no top-colour captures.
static const bool kNoTopSample = getenv("DEW_ENGINE_NO_TOP_SAMPLE") != nullptr;
// Measurement only: DEW_ENGINE_KEY_SEARCH_ON_HIDE=1 hides a focused page with the focus still in
// it, as before, so AppKit picks the next key view itself (the old arm).
static const bool kKeySearchOnHide = getenv("DEW_ENGINE_KEY_SEARCH_ON_HIDE") != nullptr;
// Kill switch: DEW_PAGE_RESIZE_IN_LAYOUT=1 resizes a page's container (and the web contents and the page view's resize
// under it) inside the layout that changed the page's frame, as before, instead of after that pass's commit
// (`-[DewHostView resizeSubviewsWithOldSize:]`).
static const bool kPageResizeInLayout = getenv("DEW_PAGE_RESIZE_IN_LAYOUT") != nullptr;

static NSTimeInterval DewUptime() {
  return NSProcessInfo.processInfo.systemUptime;
}

// Renderers Dew ended for a stuck page ("Not responding" below).
static void DewNoteRendererEndedOnPurpose(int pid);
static BOOL DewRendererEndedOnPurpose(int pid);
static BOOL DewRendererEndedRecently(NSTimeInterval seconds);

// MARK: - Ghost NSWindow runtime subclass

static const void* kGhostOwnerKey = &kGhostOwnerKey;
static const void* kGhostAllowKey = &kGhostAllowKey;
static const void* kGhostFullscreenKey = &kGhostFullscreenKey;
static const void* kGhostKeyAllowedKey = &kGhostKeyAllowedKey;
static NSInteger g_unintendedGhostKeyCount = 0;

@interface DewWeakBox : NSObject
@property(nonatomic, weak) id value;
@end
@implementation DewWeakBox
@end

static DewBrowser* GhostOwner(NSWindow* w) {
  DewWeakBox* box = objc_getAssociatedObject(w, kGhostOwnerKey);
  return box.value;
}

static BOOL GhostOrderingAllowed(NSWindow* w) {
  return [objc_getAssociatedObject(w, kGhostAllowKey) boolValue];
}

static void SetGhostOrderingAllowed(NSWindow* w, BOOL allowed) {
  objc_setAssociatedObject(w, kGhostAllowKey, @(allowed), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

// Owner-conditional method hooks installed once per class. Per-instance isa-swizzling is not possible:
// Chromium's CefNSWindow instances are already KVO-swizzled (NSKVONotifying_CefNSWindow). Each hook only
// changes behaviour for objects that carry a DewBrowser owner; everything else calls the original IMP.
static NSMutableSet<NSString*>* HookedKeys() {
  static NSMutableSet* s = [NSMutableSet set];
  return s;
}

// Replacement IMPs installed by Hook(): a subclass that inherits one is already covered (hooks are installed on the
// Chromium widget base class early, and again on each ghost's own class).
static NSMutableSet<NSValue*>* HookIMPs() {
  static NSMutableSet* s = [NSMutableSet set];
  return s;
}

// `factory` receives the original IMP and returns the replacement block.
static void Hook(Class cls, SEL sel, id (^factory)(IMP original)) {
  NSString* key = [NSString stringWithFormat:@"%@.%@", NSStringFromClass(cls), NSStringFromSelector(sel)];
  if ([HookedKeys() containsObject:key]) {
    return;
  }
  Method m = class_getInstanceMethod(cls, sel);
  if (!m) {
    return;
  }
  [HookedKeys() addObject:key];
  IMP original = method_getImplementation(m);
  if ([HookIMPs() containsObject:[NSValue valueWithPointer:(const void*)original]]) {
    return;
  }
  IMP replacement = imp_implementationWithBlock(factory(original));
  [HookIMPs() addObject:[NSValue valueWithPointer:(const void*)replacement]];
  if (!class_addMethod(cls, sel, replacement, method_getTypeEncoding(m))) {
    method_setImplementation(class_getInstanceMethod(cls, sel), replacement);
  }
}

static const void* kGhostMarkerKey = &kGhostMarkerKey;

// Set once per ghost and never cleared (outlives the owning DewBrowser while Chromium tears the window down).
static BOOL IsGhost(NSWindow* w) {
  return [objc_getAssociatedObject(w, kGhostMarkerKey) boolValue];
}

static const void* kBackgroundDialogNeedsUserKey = &kBackgroundDialogNeedsUserKey;

// Automatic profile mirrors already have Dew's approval. Their Chrome confirmation sheets must not take
// keyboard input from the user's window while the existing acceptor waits for Chrome's install-button delay.
// Keep ordinary page dialogs and the visible fallback interactive.
static BOOL IsBackgroundInstallDialog(NSWindow* w) {
  if ([objc_getAssociatedObject(w, kBackgroundDialogNeedsUserKey) boolValue]) { return NO; }
  DewBrowser* owner = GhostOwner(w.sheetParent) ?: GhostOwner(w.parentWindow);
  return owner.autoApproveStoreInstalls;
}

// The Chrome confirmation dialog an acceptor (-acceptChromeDialogWithin:) is pressing: kept nearly invisible and
// click-through until it is accepted or shown to the user. Chromium restores a new window's alpha to 1 when its first
// frame arrives (AlphaInsteadOfCATransaction), so the alpha is held here rather than set once.
static const void* kAcceptingDialogKey = &kAcceptingDialogKey;
static const CGFloat kAcceptingDialogAlpha = 0.02;
// Acceptors still waiting for their dialog to appear.
static NSInteger g_dialogAcceptorsSearching = 0;

// Marked when Chromium shows them (activationIndependence), before an acceptor has picked its dialog: any other
// window marked meanwhile gets its normal look back once no acceptor is searching.
static NSHashTable<NSWindow*>* MarkedAtShow() {
  static NSHashTable* t = [NSHashTable weakObjectsHashTable];
  return t;
}

// The dialog an acceptor has picked (it alone restores it); the others marked at show time are restored once no
// acceptor is searching.
static const void* kPickedDialogKey = &kPickedDialogKey;

static BOOL IsAcceptingDialog(NSWindow* w) {
  return [objc_getAssociatedObject(w, kAcceptingDialogKey) boolValue];
}

// Whether Chromium wants a held window to ignore the mouse (its own setting, before the hold and any it asks for during
// it): what it gets back when the hold ends, so a non-interactive overlay stays one (and hidden).
static const void* kWantsIgnoresMouseKey = &kWantsIgnoresMouseKey;

static BOOL WantsIgnoresMouse(NSWindow* w) {
  NSNumber* wanted = objc_getAssociatedObject(w, kWantsIgnoresMouseKey);
  return wanted ? wanted.boolValue : w.ignoresMouseEvents;
}

static void SetAcceptingDialog(NSWindow* w, BOOL accepting) {
  if (accepting && !IsAcceptingDialog(w)) {
    objc_setAssociatedObject(w, kWantsIgnoresMouseKey, @(w.ignoresMouseEvents), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    w.ignoresMouseEvents = YES;  // pressed through accessibility; a click there goes to what's behind (not held yet:
                                 // Chromium's own setting stays the one remembered)
  }
  objc_setAssociatedObject(w, kAcceptingDialogKey, accepting ? @YES : nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  if (!accepting) {
    objc_setAssociatedObject(w, kWantsIgnoresMouseKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);  // the live value again
  }
  if (accepting) {
    w.alphaValue = kAcceptingDialogAlpha;  // clamped by the setAlphaValue: hook from now on
  }
}

// Chromium windows shown without activating the app while Dew was in the background. They open behind the app
// in front; when Dew comes forward they come forward with it (clicking one Dew window brings only that one), so a page
// waiting on its dialog isn't left waiting on one the user can't see.
static const void* kShownBehindKey = &kShownBehindKey;

static NSHashTable<NSWindow*>* ShownBehind() {
  static NSHashTable* t = [NSHashTable weakObjectsHashTable];
  return t;
}

static void RememberShownBehind(NSWindow* w) {
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidBecomeActiveNotification
                                                    object:nil
                                                     queue:NSOperationQueue.mainQueue
                                                usingBlock:^(NSNotification*) {
                                                  for (NSWindow* b in ShownBehind().allObjects) {
                                                    if (b.isVisible && !IsGhost(b) && !IsAcceptingDialog(b)) {
                                                      [b orderFront:nil];
                                                    }
                                                  }
                                                  [ShownBehind() removeAllObjects];
                                                }];
  });
  [ShownBehind() addObject:w];
}

// A Dew window has the keyboard while the app isn't active: only a non-activating panel can (Picture-in-Picture, ⌥⌘N's
// bar), and only because the user is working in it.
static BOOL UserWorksInDewPanel(void) {
  NSWindow* key = NSApp.keyWindow;
  return key && key.isVisible && !IsGhost(key) && !IsAcceptingDialog(key) &&
         ![objc_getAssociatedObject(key, kShownBehindKey) boolValue];
}

// A Views dialog attached to a ghost (sheet or child) while an acceptor searches may be the one it picks: held nearly
// invisible from before its first frame, like one shown then (activationIndependence), and given its normal look back by
// the same sweep if no acceptor picks it.
static void MarkIfAcceptorMayPick(NSWindow* parent, NSWindow* dialog) {
  if (g_dialogAcceptorsSearching > 0 && dialog && !dialog.isVisible && IsGhost(parent) && !IsGhost(dialog) &&
      [NSStringFromClass(dialog.class) isEqualToString:@"NativeWidgetMacNSWindow"] && !DewIsHeldExtensionPrompt(dialog)) {
    SetAcceptingDialog(dialog, YES);
    [MarkedAtShow() addObject:dialog];
  }
}

// An extension's own confirmation Dew took (DewExtensionPrompts.mm): held click-through and nearly invisible (never
// key, kept out of the acceptors' sweep and search); only its answer orders it in.
static const void* kHeldPromptKey = &kHeldPromptKey;

BOOL DewIsHeldExtensionPrompt(NSWindow* w) {
  return w && [objc_getAssociatedObject(w, kHeldPromptKey) boolValue];
}

void DewHoldExtensionPrompt(NSWindow* w) {
  objc_setAssociatedObject(w, kHeldPromptKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  [MarkedAtShow() removeObject:w];
  objc_setAssociatedObject(w, kPickedDialogKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  SetAcceptingDialog(w, YES);
}

BOOL DewIsInternalPageWindow(NSWindow* w) {
  DewBrowser* owner = w ? GhostOwner(w) : nil;
  return owner && owner.isInternal;
}

NSInteger DewDialogAcceptorsSearching(void) {
  return g_dialogAcceptorsSearching;
}

static BOOL GhostKeyAllowed(NSWindow* w) {
  return [objc_getAssociatedObject(w, kGhostKeyAllowedKey) boolValue];
}

// Browsers Chrome created itself (extension chrome.tabs.create / windows.create) live in a Chrome UI window that
// Chrome shows on its own: it activates the app, makes the window key, and restores its alpha to 1 when the first
// frame arrives. Their DewBrowser registers here at OnAfterCreated — before Chrome shows the window — and the window
// hooks below turn the window into a ghost the moment Chrome first tries to activate or show it, so it is never on
// screen, key or clickable (measured before: key after ~50 ms, then visible at alpha 1 over the host window).
@interface DewBrowser (ForeignAdoption)
- (BOOL)claimForeignWindow:(NSWindow*)w;
- (BOOL)hasForeignWindow;
- (void)foreignWindowSetFrame:(NSRect)frame;
- (NSRect)webContentsRectInScreen;
- (void)countChromeUIWindow:(NSString*)verdict;
@end

// Kill switch for the Chrome-UI hiding of adopted windows (insets measured before the web contents leave the window,
// then kept up with Chromium's layout; bubbles anchored in the hidden UI): the old one-shot measurement, as before.
static BOOL ChromeUITrackingDisabled() {
  static const BOOL disabled = getenv("DEW_ENGINE_NO_CHROME_UI_TRACKING") != nullptr;
  return disabled;
}

// Our own browsers disable Chrome's status bubble (and zoom bubble) through CefBrowserSettings, but Chrome-created ones
// get default settings (no CEF API to change them), so hovering a link would show Chrome's status bubble — a separate,
// non-interactive child widget window of the adopted Chrome window — over Dew. Such overlays of adopted Chrome windows
// are kept transparent; the app gets the hovered URL through didHoverLink as for its own tabs. Interactive child
// windows (autofill, pickers, dialogs) are left alone.
static const void* kSuppressedOverlayKey = &kSuppressedOverlayKey;
// Decided once: a child window of an adopted Chrome window that reaches into its hidden UI but is kept as it is.
static const void* kKeptChromeUIWindowKey = &kKeptChromeUIWindowKey;

static BOOL IsSuppressedOverlay(NSWindow* w) {
  return [objc_getAssociatedObject(w, kSuppressedOverlayKey) boolValue];
}

// An adopted Chrome window's tab strip, toolbar and location bar sit above the host view, out of sight (the ghost is
// extended by the web contents' insets). A child widget window reaching into that band was placed from there:
//  - a dialog centred over the web contents: tab- and browser-modal dialogs (print preview, Chrome's confirmations;
//    its passkey dialogs too, which Dew doesn't let show) are placed at the middle of the contents with their
//    top 3 px above the toolbar's bottom (kConstrainedWindowOverlap). Kept: the page needs its answer.
//  - a bubble anchored at the location bar's left icon (TOP_LEFT arrow: device choosers, FedCM, site info). Kept as
//    before: a page's request waits on it (Dew's own choosers aren't there yet).
//  - anything else is anchored further right in the toolbar: the app menu and extension buttons ("<extension> is
//    disabled — accept the new permissions", seen in 0.0.41), the profile button, the omnibox's own icons (zoom,
//    passwords, translate, install). It would point at nothing over Dew: kept transparent, click-through, never key.
typedef NS_ENUM(NSInteger, DewChromeUIPlacement) { DewChromeUIOutside, DewChromeUIKept, DewChromeUIHidden };

static DewChromeUIPlacement ChromeUIPlacement(NSWindow* child, NSWindow* parent) {
  if (ChromeUITrackingDisabled()) {
    return DewChromeUIOutside;
  }
  // Chrome's top-chrome overlay of an (emulated) full-screen window: its tab strip and toolbar, revealed on hover.
  if ([NSStringFromClass(child.class) isEqualToString:@"NativeWidgetMacOverlayNSWindow"]) {
    return DewChromeUIHidden;
  }
  const NSRect web = [GhostOwner(parent) webContentsRectInScreen];
  const NSRect f = child.frame;
  if (NSIsEmptyRect(web)) {
    // No Chrome UI above the web contents (Chromium patch 0019 gives Chrome's own windows none; or nothing measured
    // yet): no band. A window centred over the page is the page's: a tab-modal dialog, which fades in click-through (and
    // may first show short: Chrome's security key dialog did at 56 pt, then 300), or Chrome's "Press Esc to exit full
    // screen" bubble, which Dew's own pages show too. Kept, so the non-interactive overlay rule doesn't take them.
    const NSRect content = [parent contentRectForFrameRect:parent.frame];
    return fabs(NSMidX(f) - NSMidX(content)) <= 2 ? DewChromeUIKept : DewChromeUIOutside;
  }
  if (NSMaxY(f) <= NSMaxY(web) + 1) {
    return DewChromeUIOutside;
  }
  if (fabs(NSMidX(f) - NSMidX(web)) <= 2) {
    return DewChromeUIKept;
  }
  const NSRect band = [parent contentRectForFrameRect:parent.frame];
  if (NSMinX(f) < NSMinX(band) + 200 && NSMidX(f) < NSMidX(web)) {
    return DewChromeUIKept;
  }
  return DewChromeUIHidden;
}

// The window to give the keyboard back to when a hidden bubble had taken it: the frontmost real window.
static void HandKeyBack(NSWindow* from) {
  for (NSWindow* o in NSApp.orderedWindows) {
    if (o != from && o.isVisible && !IsGhost(o) && !IsSuppressedOverlay(o) && o.canBecomeKeyWindow) {
      [o makeKeyWindow];
      return;
    }
  }
}

// What ShouldSuppressOverlay hides, asked of a window the acceptor might take for Chrome's dialog (held windows are
// exempt there, so it can't have marked one shown while an acceptor searched): a bubble of an adopted window's hidden
// toolbar, or one of its non-interactive overlays. Chrome's own dialogs are top-level or centred, and never are.
static BOOL IsChromeUIOfAdoptedWindowIn(NSWindow* w, NSWindow* parent) {
  if (!parent || !IsGhost(parent) || IsGhost(w) || ![NSStringFromClass(w.class) containsString:@"NativeWidget"] ||
      ![GhostOwner(parent) hasForeignWindow]) {
    return NO;
  }
  const DewChromeUIPlacement placement = ChromeUIPlacement(w, parent);
  return placement == DewChromeUIHidden || (placement == DewChromeUIOutside && WantsIgnoresMouse(w));
}

static BOOL IsChromeUIOfAdoptedWindow(NSWindow* w) {
  return IsChromeUIOfAdoptedWindowIn(w, w.parentWindow);
}

static BOOL ShouldSuppressOverlay(NSWindow* child) {
  // Chrome's confirmation an acceptor is pressing (kept nearly invisible by its own rules), or shown to the person after
  // all: never hidden as Chrome UI.
  if (IsAcceptingDialog(child) || [objc_getAssociatedObject(child, kBackgroundDialogNeedsUserKey) boolValue]) {
    return NO;
  }
  if (IsSuppressedOverlay(child)) {
    return YES;
  }
  if ([objc_getAssociatedObject(child, kKeptChromeUIWindowKey) boolValue]) {
    return NO;
  }
  NSWindow* parent = child.parentWindow;
  if (!parent || !IsGhost(parent) || IsGhost(child) || ![NSStringFromClass(child.class) containsString:@"NativeWidget"] ||
      ![GhostOwner(parent) hasForeignWindow]) {
    return NO;
  }
  const DewChromeUIPlacement placement = ChromeUIPlacement(child, parent);
  if (placement == DewChromeUIKept) {
    objc_setAssociatedObject(child, kKeptChromeUIWindowKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [GhostOwner(parent) countChromeUIWindow:@"kept"];
    Log("adopted Chrome window: keeping its dialog / location-bar bubble %s %s", NSStringFromClass(child.class).UTF8String,
        NSStringFromRect(child.frame).UTF8String);
    return NO;
  }
  // In the band it is a toolbar bubble, clickable yet or not (some take the mouse only after their show animation);
  // outside it, a non-interactive overlay.
  const BOOL bubble = placement == DewChromeUIHidden;
  if (!bubble && !child.ignoresMouseEvents) {
    return NO;
  }
  objc_setAssociatedObject(child, kSuppressedOverlayKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  [GhostOwner(parent) countChromeUIWindow:bubble ? @"bubble" : @"overlay"];
  Log("adopted Chrome window: hiding its %s %s %s", bubble ? "bubble anchored in Chrome's hidden toolbar" : "non-interactive overlay",
      NSStringFromClass(child.class).UTF8String, NSStringFromRect(child.frame).UTF8String);
  if (bubble) {
    child.ignoresMouseEvents = YES;
    if (child.isKeyWindow) {
      HandKeyBack(child);  // Chrome activated the bubble when it showed it
    }
  }
  return YES;
}

// Every live browser (weak): pages that share a renderer see each other's JS dialogs ("Not responding").
static NSHashTable<DewBrowser*>* LiveBrowsers() {
  static NSHashTable<DewBrowser*>* live = [NSHashTable weakObjectsHashTable];
  return live;
}

// Windows whose shell is sliding (`+setGhostMovesHeld:forWindow:`).
static NSHashTable<NSWindow*>* GhostMovesHeldWindows() {
  static NSHashTable* t = [NSHashTable weakObjectsHashTable];
  return t;
}

static NSHashTable<DewBrowser*>* PendingForeignAdoptions() {
  static NSHashTable* t = [NSHashTable weakObjectsHashTable];
  return t;
}

// YES if `w` is a ghost, or became one because a pending foreign browser lives in it.
static BOOL IsOrClaimGhost(NSWindow* w) {
  if (IsGhost(w)) {
    return YES;
  }
  if (PendingForeignAdoptions().count == 0) {
    return NO;
  }
  for (DewBrowser* b in PendingForeignAdoptions().allObjects) {
    if ([b claimForeignWindow:w]) {
      return YES;
    }
  }
  return NO;
}

// The window server's own alpha for a window, as Chromium's modal animations set it (CGSSetWindowAlpha, private).
static void SetWindowServerAlpha(NSWindow* w, CGFloat alpha) {
  typedef int32_t (*SetAlphaFn)(int32_t connection, int32_t window, float alpha);
  typedef int32_t (*ConnectionFn)(void);
  static SetAlphaFn setAlpha = (SetAlphaFn)dlsym(RTLD_DEFAULT, "CGSSetWindowAlpha");
  static ConnectionFn connection = (ConnectionFn)dlsym(RTLD_DEFAULT, "_CGSDefaultConnection");
  if (setAlpha && connection && w.windowNumber > 0) {
    setAlpha(connection(), (int32_t)w.windowNumber, (float)alpha);
  }
}

// Chrome's modal dialogs (the Web Store install confirmation, uninstall and re-enable ones, an extension's own) come
// and go with ConstrainedWindowAnimationShow / Hide / Pulse, which set the window server's alpha directly
// (CGSSetWindowAlpha: a fade from 0, then 1 at the end), never through -setAlphaValue:, so past the hold above: the
// dialog an acceptor held at 0.02 faded in and stayed fully visible until it was pressed, though AppKit still read
// 0.02 (measured: the window server's alpha 0.06 → 0.86 within 120 ms, 156 and 158 alike). For a window held nearly
// invisible, the animation's steps leave the window server's alpha at the window's own: no fade, no warp.
// Set on an animation once one of its steps ran Chromium's own code (a warp may be on the window from then).
static const void* kModalAnimationRanKey = &kModalAnimationRanKey;

static BOOL ModalAnimationRan(id animation) {
  return [objc_getAssociatedObject(animation, kModalAnimationRanKey) boolValue];
}

// Whether this step of `animation` keeps `w` held. Besides a window already held, a dialog appearing while an acceptor
// searches is taken here as activationIndependence takes one (shown inactive, with Dew behind or activation suppressed,
// it isn't asked): only by a Show none of whose steps ran Chromium's code yet, so a modal already on screen (pulsed, or
// closing) is never taken, and a window is never left with a warp a skipped end step would have cleared.
static BOOL HoldAgainstModalAnimation(id animation, NSWindow* w) {
  if (!w || IsGhost(w)) {
    return NO;
  }
  if (IsAcceptingDialog(w) || DewIsHeldExtensionPrompt(w)) {
    return YES;
  }
  static Class show = NSClassFromString(@"ConstrainedWindowAnimationShow");
  if (g_dialogAcceptorsSearching > 0 && show && [animation isKindOfClass:show] && !ModalAnimationRan(animation) &&
      [NSStringFromClass(w.class) isEqualToString:@"NativeWidgetMacNSWindow"] && !IsChromeUIOfAdoptedWindow(w)) {
    SetAcceptingDialog(w, YES);
    [MarkedAtShow() addObject:w];
    return YES;
  }
  return NO;
}

static NSWindow* ModalAnimationWindow(id animation) {
  id w = nil;
  @try {
    w = [animation valueForKey:@"window"];
  } @catch (NSException*) {
  }
  return [w isKindOfClass:NSWindow.class] ? w : nil;
}

static void InstallModalAnimationHooks(void) {
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    int installed = 0;
    NSMutableArray<NSString*>* missing = [NSMutableArray array];
    for (NSString* name in @[ @"ConstrainedWindowAnimationShow", @"ConstrainedWindowAnimationHide", @"ConstrainedWindowAnimationPulse" ]) {
      Class cls = NSClassFromString(name);
      for (NSString* step in @[ @"setWindowStateForStart", @"setWindowStateForValue:", @"setWindowStateForEnd" ]) {
        SEL sel = NSSelectorFromString(step);
        if (!cls || !class_getInstanceMethod(cls, sel)) {
          [missing addObject:[NSString stringWithFormat:@"%@.%@", name, step]];
          continue;
        }
        installed++;
        const BOOL end = [step isEqualToString:@"setWindowStateForEnd"];
        if ([step hasSuffix:@":"]) {
          Hook(cls, sel, ^id(IMP orig) {
            return ^(id self, float progress) {
              NSWindow* w = ModalAnimationWindow(self);
              if (HoldAgainstModalAnimation(self, w)) {
                SetWindowServerAlpha(w, w.alphaValue);
                return;
              }
              objc_setAssociatedObject(self, kModalAnimationRanKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
              ((void (*)(id, SEL, float))orig)(self, sel, progress);
            };
          });
          continue;
        }
        Hook(cls, sel, ^id(IMP orig) {
          return ^(id self) {
            NSWindow* w = ModalAnimationWindow(self);
            if (HoldAgainstModalAnimation(self, w)) {
              // Held after Chromium's steps ran (picked mid-fade): its end step still clears their warp.
              if (end && ModalAnimationRan(self)) {
                ((void (*)(id, SEL))orig)(self, sel);
              }
              SetWindowServerAlpha(w, w.alphaValue);
              return;
            }
            objc_setAssociatedObject(self, kModalAnimationRanKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            ((void (*)(id, SEL))orig)(self, sel);
          };
        });
      }
    }
    // A class or step renamed in an engine update shows here: Chrome's modal dialogs would fade in past the hold again.
    Log("modal animation hooks: %d of 9 installed%s%s", installed, missing.count ? "; missing " : "",
        [missing componentsJoinedByString:@", "].UTF8String);
  });
}

static void InstallGhostWindowHooks(Class cls) {
  InstallModalAnimationHooks();
  // Never key, except during DewBrowser.activate (a synchronous key round-trip that makes Chrome's
  // BrowserList::SetLastActive follow the Dew tab).
  Hook(cls, @selector(canBecomeKeyWindow), ^id(IMP orig) {
    return ^BOOL(NSWindow* self) {
      // An extension's confirmation Dew took never gets the keyboard: Return there would press its default button.
      if (IsBackgroundInstallDialog(self) || DewIsHeldExtensionPrompt(self)) { return NO; }
      if (IsGhost(self)) {
        return GhostKeyAllowed(self);
      }
      if (IsSuppressedOverlay(self) && ShouldSuppressOverlay(self)) {
        return NO;
      }
      return ((BOOL(*)(id, SEL))orig)(self, @selector(canBecomeKeyWindow));
    };
  });
  Hook(cls, @selector(canBecomeMainWindow), ^id(IMP orig) {
    return ^BOOL(NSWindow* self) {
      if (IsGhost(self)) {
        return NO;
      }
      return ((BOOL(*)(id, SEL))orig)(self, @selector(canBecomeMainWindow));
    };
  });
  Hook(cls, @selector(becomeKeyWindow), ^id(IMP orig) {
    return ^(NSWindow* self) {
      ((void (*)(id, SEL))orig)(self, @selector(becomeKeyWindow));
      if (IsGhost(self) && !GhostKeyAllowed(self)) {
        // Should be impossible (canBecomeKeyWindow == NO); hand key status straight back.
        g_unintendedGhostKeyCount++;
        Log("ghost window became key (count=%ld); restoring", (long)g_unintendedGhostKeyCount);
        NSWindow* parent = self.parentWindow;
        dispatch_async(dispatch_get_main_queue(), ^{
          if (parent.isVisible && parent.canBecomeKeyWindow) {
            [parent makeKeyWindow];
          } else if (NSApp.mainWindow && NSApp.mainWindow != self) {
            [NSApp.mainWindow makeKeyWindow];
          }
        });
      }
    };
  });
  Hook(cls, @selector(makeKeyWindow), ^id(IMP orig) {
    return ^(NSWindow* self) {
      if (IsBackgroundInstallDialog(self)) { return; }
      if (IsGhost(self) && !GhostKeyAllowed(self)) {
        return;
      }
      if (IsSuppressedOverlay(self) && ShouldSuppressOverlay(self)) {
        return;
      }
      ((void (*)(id, SEL))orig)(self, @selector(makeKeyWindow));
    };
  });
  Hook(cls, @selector(makeMainWindow), ^id(IMP orig) {
    return ^(NSWindow* self) {
      if (IsGhost(self)) {
        return;
      }
      ((void (*)(id, SEL))orig)(self, @selector(makeMainWindow));
    };
  });
  // Chromium asks to activate the window (window.focus(), PiP "back to tab", extension tabs.update...):
  // never reorder/activate the ghost; tell the owner, which asks the app.
  Hook(cls, @selector(makeKeyAndOrderFront:), ^id(IMP orig) {
    return ^(NSWindow* self, id sender) {
      if (DewTakeExtensionPromptBeforeShow(self)) {
        return;  // an extension's own confirmation: Dew asks (DewExtensionPrompts.mm)
      }
      if (IsBackgroundInstallDialog(self)) {
        [self orderFront:sender];
        return;
      }
      const BOOL wasGhost = IsGhost(self);
      if (!wasGhost && self.parentWindow && ShouldSuppressOverlay(self)) {
        [self orderFront:sender];  // a bubble in an adopted window's hidden Chrome UI: shown (transparent), never key
        return;
      }
      if (!wasGhost && !IsOrClaimGhost(self)) {
        ((void (*)(id, SEL, id))orig)(self, @selector(makeKeyAndOrderFront:), sender);
        return;
      }
      if (wasGhost) {
        [GhostOwner(self) ghostActivationRequested];
      }
    };
  });
  // Chromium activates the app before showing a widget unless the window is activation-independent: ghosts are
  // (the app decides about activation).
  Hook(cls, NSSelectorFromString(@"activationIndependence"), ^id(IMP orig) {
    return ^bool(NSWindow* self) {
      if (IsOrClaimGhost(self)) {
        return true;
      }
      // An extension's own confirmation is taken as Chromium shows it (it may come as a child of Dew's window, which no
      // hook here sees ordered in): held click-through and nearly invisible, never key, until Dew's prompt answers it.
      if (DewTakeExtensionPromptBeforeShow(self) && DewIsHeldExtensionPrompt(self)) {
        return true;
      }
      // A Chrome confirmation Dew already approved (Web Store install), shown as its own window because the page sits
      // in Dew's window: it's pressed without being seen, so it's held nearly invisible from its first frame.
      if (g_dialogAcceptorsSearching > 0 && !self.isVisible && !DewIsHeldExtensionPrompt(self)) {
        SetAcceptingDialog(self, YES);
        [MarkedAtShow() addObject:self];
      }
      // Dew alone decides when it comes forward: Chromium activates the app to show a window (a dialog, a
      // chooser, DevTools…) unless the window is activation-independent, past AppActivation. While Dew isn't the
      // active app, or the app keeps itself from activating (dev instances, background test runs, a `dew` command
      // running), every Chromium window is: it opens behind the app in front (measured: an inactive app's
      // makeKeyAndOrderFront: lands below the active app's windows), without the keyboard. With Dew in front nothing
      // changes.
      // The user is working in Dew also when one of its non-activating panels has the keyboard without the app being
      // active (a page in Picture-in-Picture, ⌥⌘N's bar): what that page opens shows as Chromium shows it.
      if ((!NSApp.isActive && !UserWorksInDewPanel()) || !DewAppMayActivate()) {
        if (![objc_getAssociatedObject(self, kShownBehindKey) boolValue]) {
          objc_setAssociatedObject(self, kShownBehindKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
          Log("chromium window %s shown without activating the app (%s)", NSStringFromClass(self.class).UTF8String,
              NSApp.isActive ? "activation suppressed" : "Dew is in the background");
        }
        if (!NSApp.isActive) {
          RememberShownBehind(self);
        }
        return true;
      }
      return ((bool (*)(id, SEL))orig)(self, NSSelectorFromString(@"activationIndependence"));
    };
  });
  // Chromium setting the frame of a window it created (`foreignWindowSetFrame:`): before reparenting, that's the size
  // Chrome lays it out at (the popup card's size, should the web contents not be seen in it); after, an extension
  // resizing its popup window (`chrome.windows.update` width / height, the page's `window.resizeTo`), which the card
  // follows. Chromium's NativeWidgetNSWindowBridge::SetBounds goes through setFrame:display:animate:; Dew's syncGeometry
  // uses setFrame:display: and marks itself anyway.
  Hook(cls, @selector(setFrame:display:animate:), ^id(IMP orig) {
    return ^(NSWindow* self, NSRect frame, BOOL display, BOOL animate) {
      ((void (*)(id, SEL, NSRect, BOOL, BOOL))orig)(self, @selector(setFrame:display:animate:), frame, display, animate);
      if (IsGhost(self)) {
        [GhostOwner(self) foreignWindowSetFrame:frame];
      }
    };
  });
  // Chromium's inactive show (orderWindow:NSWindowBelow / orderFrontKeepWindowKeyState). Only blocks ordering a ghost
  // in from off screen without a parent — i.e. not Dew's own ordering (allowed flag) nor AppKit re-ordering
  // child windows.
  Hook(cls, @selector(orderWindow:relativeTo:), ^id(IMP orig) {
    return ^(NSWindow* self, NSWindowOrderingMode place, NSInteger other) {
      if (place != NSWindowOut && DewTakeExtensionPromptBeforeShow(self)) {
        return;
      }
      if (place != NSWindowOut && !self.isVisible && !self.parentWindow && !GhostOrderingAllowed(self) &&
          IsOrClaimGhost(self)) {
        return;
      }
      ((void (*)(id, SEL, NSWindowOrderingMode, NSInteger))orig)(self, @selector(orderWindow:relativeTo:), place, other);
    };
  });
  // A ghost is always fully transparent, whatever Chromium restores (e.g. its pending alpha after the first frame);
  // so are the non-interactive overlays of adopted Chrome windows (the status bubble).
  Hook(cls, @selector(setAlphaValue:), ^id(IMP orig) {
    return ^(NSWindow* self, CGFloat alpha) {
      const BOOL hide = IsGhost(self) || ShouldSuppressOverlay(self);
      const CGFloat value = hide ? 0.0 : (IsAcceptingDialog(self) ? MIN(alpha, kAcceptingDialogAlpha) : alpha);
      ((void (*)(id, SEL, CGFloat))orig)(self, @selector(setAlphaValue:), value);
    };
  });
  // Click-through stays: the dialog an acceptor is pressing, and a hidden overlay or bubble of an adopted Chrome window
  // (Chromium makes a widget take the mouse again once its show animation ends: the zoom bubble, measured, was
  // transparent but clickable 20 ms after it showed).
  Hook(cls, @selector(setIgnoresMouseEvents:), ^id(IMP orig) {
    return ^(NSWindow* self, BOOL ignores) {
      if (IsAcceptingDialog(self)) {
        objc_setAssociatedObject(self, kWantsIgnoresMouseKey, @(ignores), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
      }
      const BOOL hidden = !ignores && !IsGhost(self) && IsSuppressedOverlay(self) && ShouldSuppressOverlay(self);
      ((void (*)(id, SEL, BOOL))orig)(self, @selector(setIgnoresMouseEvents:), ignores || IsAcceptingDialog(self) || hidden);
    };
  });
  Hook(cls, @selector(addChildWindow:ordered:), ^id(IMP orig) {
    return ^(NSWindow* self, NSWindow* child, NSWindowOrderingMode place) {
      (void)DewTakeExtensionPromptAttaching(child, self);
      // Chrome UI of an adopted window isn't held: F66 hides it at once, and the acceptor never takes it for its dialog.
      if (!IsChromeUIOfAdoptedWindowIn(child, self)) {
        MarkIfAcceptorMayPick(self, child);
      }
      ((void (*)(id, SEL, NSWindow*, NSWindowOrderingMode))orig)(self, @selector(addChildWindow:ordered:), child, place);
      if (IsGhost(self) && child && ShouldSuppressOverlay(child)) {
        child.alphaValue = 0.0;
      }
    };
  });
  // Chrome's browser-modal dialogs (extension install / uninstall / re-enable confirmations) are sheets of the page's
  // window, attached before they're shown: marked as at show time (activationIndependence) while an acceptor searches.
  Hook(cls, @selector(beginSheet:completionHandler:), ^id(IMP orig) {
    return ^(NSWindow* self, NSWindow* sheet, void (^handler)(NSModalResponse)) {
      // An extension's own confirmation as a sheet of its page's ghost (a popup in Dew's window): taken and held, still
      // attached as Chrome expects, until Dew's prompt answers it.
      (void)DewTakeExtensionPromptAttaching(sheet, self);
      MarkIfAcceptorMayPick(self, sheet);
      ((void (*)(id, SEL, NSWindow*, id))orig)(self, @selector(beginSheet:completionHandler:), sheet, handler);
    };
  });
  for (NSString* name in @[ @"orderFront:", @"orderFrontRegardless" ]) {
    SEL sel = NSSelectorFromString(name);
    BOOL hasArg = [name hasSuffix:@":"];
    Hook(cls, sel, ^id(IMP orig) {
      if (hasArg) {
        return ^(NSWindow* self, id sender) {
          if (DewTakeExtensionPromptBeforeShow(self) || (IsOrClaimGhost(self) && !GhostOrderingAllowed(self))) {
            return;
          }
          ((void (*)(id, SEL, id))orig)(self, sel, sender);
        };
      }
      return ^(NSWindow* self) {
        if (DewTakeExtensionPromptBeforeShow(self) || (IsOrClaimGhost(self) && !GhostOrderingAllowed(self))) {
          return;
        }
        ((void (*)(id, SEL))orig)(self, sel);
      };
    });
  }
  // HTML fullscreen must be presented by Dew UI, never by fullscreening the invisible ghost.
  // Emulate the AppKit transition so Chromium's fullscreen state machine completes without the window changing.
  Hook(cls, @selector(toggleFullScreen:), ^id(IMP orig) {
    return ^(NSWindow* self, id sender) {
      if (!IsGhost(self)) {
        ((void (*)(id, SEL, id))orig)(self, @selector(toggleFullScreen:), sender);
        return;
      }
      BOOL entering = ![objc_getAssociatedObject(self, kGhostFullscreenKey) boolValue];
      __weak NSWindow* weakSelf = self;
      dispatch_async(dispatch_get_main_queue(), ^{
        NSWindow* w = weakSelf;
        if (!w) {
          return;
        }
        id delegate = w.delegate;
        NSNotification* will = [NSNotification
            notificationWithName:entering ? NSWindowWillEnterFullScreenNotification : NSWindowWillExitFullScreenNotification
                          object:w];
        NSNotification* did = [NSNotification
            notificationWithName:entering ? NSWindowDidEnterFullScreenNotification : NSWindowDidExitFullScreenNotification
                          object:w];
        SEL willSel = entering ? @selector(windowWillEnterFullScreen:) : @selector(windowWillExitFullScreen:);
        SEL didSel = entering ? @selector(windowDidEnterFullScreen:) : @selector(windowDidExitFullScreen:);
        if ([delegate respondsToSelector:willSel]) {
          ((void (*)(id, SEL, id))objc_msgSend)(delegate, willSel, will);
        }
        objc_setAssociatedObject(w, kGhostFullscreenKey, @(entering), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if ([delegate respondsToSelector:didSel]) {
          ((void (*)(id, SEL, id))objc_msgSend)(delegate, didSel, did);
        }
      });
    };
  });
}

// Observes subviews Chromium adds to the ghost's content view (a re-attached WebContentsViewCocoa after a
// WebContents swap, or any other native view) so the browser can move them back into its host view.
static void InstallContentViewHooks(Class cls) {
  Hook(cls, @selector(didAddSubview:), ^id(IMP orig) {
    return ^(NSView* self, NSView* sub) {
      ((void (*)(id, SEL, id))orig)(self, @selector(didAddSubview:), sub);
      DewBrowser* owner = self.window ? GhostOwner(self.window) : nil;
      if (owner) {
        dispatch_async(dispatch_get_main_queue(), ^{
          [owner performSelector:@selector(ghostContentChanged)];
        });
      }
    };
  });
}

// Layout changes of an adopted Chrome window followed per second (followForeignLayout); tests lower it.
static NSInteger g_foreignLayoutBurstLimit = 10;

void DewSetForeignLayoutBurstLimit(NSInteger limit) {
  g_foreignLayoutBurstLimit = MAX(1, limit);
}

NSInteger DewUnintendedGhostKeyCount() {
  return g_unintendedGhostKeyCount;
}

BOOL DewIsGhostWindow(NSWindow* window) {
  return window && IsGhost(window);
}

NSInteger DewGhostWindowCount() {
  NSInteger n = 0;
  for (NSWindow* w in NSApp.windows) {
    if (IsGhost(w) && w.isVisible) {
      n++;
    }
  }
  return n;
}

// RenderWidgetHostViewCocoa: drop hover/move events while the owner ignores mouse moves (modals / floating
// sidebar over the page). Tracking areas fire regardless of overlaying views.
static const void* kRWHVOwnerKey = &kRWHVOwnerKey;
// The page containers -setVisible:NO is hiding with the keyboard focus inside (a stack: a hide can run inside another).
// Their views have no next key view meanwhile, so AppKit gives the focus to the window instead of searching the whole
// window for one. Main thread only.
static NSMutableArray<NSView*>* HidingFocusedContainers() {
  static NSMutableArray<NSView*>* containers = [NSMutableArray array];
  return containers;
}
static NSUInteger g_keySearchesSkipped = 0;
static BOOL SkipsKeySearch(NSView* view) {
  for (NSView* container in HidingFocusedContainers()) {
    if (view == container || [view isDescendantOf:container]) {
      ++g_keySearchesSkipped;
      return YES;
    }
  }
  return NO;
}
// Chromium's `_hasOpenMouseDown` (a drag started in this page keeps its events); nil when there's no such BOOL ivar.
static NSNumber* RWHVHasOpenMouseDown(NSView* rwhv) {
  Ivar iv = class_getInstanceVariable(rwhv.class, "_hasOpenMouseDown");
  const char* type = iv ? ivar_getTypeEncoding(iv) : nullptr;
  if (!type || (type[0] != 'c' && type[0] != 'B')) {
    return nil;
  }
  return @(*(BOOL*)((uint8_t*)(__bridge void*)rwhv + ivar_getOffset(iv)));
}

// What Chromium's -shouldIgnoreMouseEvent: asks the window's content view, asked of what's over it: Dew's layers beside
// the content view in the frame view marked `dew.layerOverContent` (the command layer, CommandLayer.swift, and the
// toast layer, ToastLayerHost.swift), so never AppKit's title bar over a page's top. Asked of the content view, a page
// under a layer would be what the pointer is over: a page under the command bar's backdrop would take the pointer's
// moves. Nil when no layer takes the point (Chromium's own answer stands).
static NSView* HitOverContentView(NSWindow* w, NSPoint pointInWindow) {
  NSView* content = w.contentView;
  NSView* frame = content.superview;
  if (!frame) {
    return nil;
  }
  NSArray<NSView*>* subviews = frame.subviews;
  NSUInteger own = [subviews indexOfObjectIdenticalTo:content];
  if (own == NSNotFound) {
    return nil;
  }
  const NSPoint point = [frame convertPoint:pointInWindow fromView:nil];
  for (NSUInteger i = subviews.count; i > own + 1; --i) {
    NSView* layer = subviews[i - 1];
    if (![layer.identifier isEqualToString:@"dew.layerOverContent"]) {
      continue;
    }
    if (NSView* hit = [layer hitTest:point]) {
      return hit;
    }
  }
  return nil;
}

// Chromium 156's `enum class AcceptMouseEvents` (content/public/browser/render_widget_host_view_mac_delegate.h), what
// -acceptsMouseEventsOption returns (an int underneath).
enum : int {
  kAcceptMouseEventsWhenInActiveWindow = 0,   // only when the window is active
  kAcceptMouseEventsWhenInActiveApp = 1,      // when any window of the app is active
  kAcceptMouseEventsAlways = 2,
};

// Chromium's walk in -shouldIgnoreMouseEvent: from `hit`: another page's view on the way (a drag of this page aside),
// or not this page's view.
static BOOL RWHVIgnoresHit(NSView* rwhv, NSView* hit, BOOL openMouseDown) {
  BOOL hitSelf = NO;
  for (NSView* v = hit; v; v = v.superview) {
    if (v == rwhv) {
      hitSelf = YES;
    }
    if ([v isKindOfClass:rwhv.class] && v != rwhv && !openMouseDown) {
      return YES;
    }
  }
  return !hitSelf && !openMouseDown;
}

// The page under `rwhv` ignores the pointer now: something of Dew's covers it (`-setIgnoresMouseMoves:`).
static BOOL RWHVShielded(NSView* rwhv) {
  DewWeakBox* box = objc_getAssociatedObject(rwhv, kRWHVOwnerKey);
  DewBrowser* owner = box.value;
  return owner && [owner ignoresMouseMoves];
}

static void InstallRWHVHooks(Class cls) {
  SEL ignoreSel = NSSelectorFromString(@"shouldIgnoreMouseEvent:");
  Hook(cls, ignoreSel, ^id(IMP orig) {
    return ^BOOL(NSView* self, NSEvent* e) {
      const BOOL ignore = ((BOOL (*)(id, SEL, id))orig)(self, ignoreSel, e);
      NSWindow* w = self.window;
      NSView* over = w ? HitOverContentView(w, e.locationInWindow) : nil;
      NSNumber* openMouseDown = over ? RWHVHasOpenMouseDown(self) : nil;
      if (!over || !openMouseDown) {
        return ignore;
      }
      // Chromium's AcceptMouseEvents policy first, as it does before its walk: a move in a window or app it doesn't take
      // them in stays dropped. Unknown: Chromium's answer stands.
      if (e.type == NSEventTypeMouseMoved) {
        SEL optionSel = NSSelectorFromString(@"acceptsMouseEventsOption");
        if (![self respondsToSelector:optionSel]) {
          return ignore;
        }
        const int option = ((int (*)(id, SEL))objc_msgSend)(self, optionSel);
        if (option == kAcceptMouseEventsWhenInActiveWindow && !w.isMainWindow && !w.isKeyWindow) {
          return YES;
        }
        if (option == kAcceptMouseEventsWhenInActiveApp && !NSApp.isActive) {
          return YES;
        }
        if (option < kAcceptMouseEventsWhenInActiveWindow || option > kAcceptMouseEventsAlways) {
          return ignore;
        }
      }
      return RWHVIgnoresHit(self, over, openMouseDown.boolValue);
    };
  });
  for (NSString* name in @[ @"nextValidKeyView", @"previousValidKeyView" ]) {
    SEL keySel = NSSelectorFromString(name);
    Hook(cls, keySel, ^id(IMP orig) {
      return ^NSView*(NSView* self) {
        if (HidingFocusedContainers().count && SkipsKeySearch(self)) {
          return nil;
        }
        return ((NSView * (*)(id, SEL)) orig)(self, keySel);
      };
    });
  }
  for (NSString* selName in @[ @"mouseMoved:", @"mouseEntered:", @"mouseExited:" ]) {
    SEL sel = NSSelectorFromString(selName);
    Hook(cls, sel, ^id(IMP orig) {
      return ^(NSView* self, NSEvent* e) {
        if (RWHVShielded(self)) {
          return;
        }
        ((void (*)(id, SEL, id))orig)(self, sel, e);
      };
    });
  }
  // A covered page's pointer stays under what covers it. Chromium keeps a cursor rect over the page's whole visible rect
  // with the page's last cursor, and Dew's layers beside the root over the page (Settings and the other command modals)
  // set no pointer of their own over their empty parts: the page's showed there, and a page that had hidden it
  // (`cursor: none`, a video player when idle) left the pointer invisible over them, never updated since the covered
  // page gets no moves. Covered, the page adds no cursor rect, and sets no cursor: not
  // one it sends meanwhile, nor Chromium 158's re-set on a move (both ask `-shouldChangeCurrentCursor`; without that
  // method the hook isn't installed). `-setIgnoresMouseMoves:` rebuilds its rects when that changes.
  SEL rectsSel = @selector(resetCursorRects);
  Hook(cls, rectsSel, ^id(IMP orig) {
    return ^(NSView* self) {
      if (RWHVShielded(self)) {
        return;
      }
      ((void (*)(id, SEL))orig)(self, rectsSel);
    };
  });
  SEL changeSel = NSSelectorFromString(@"shouldChangeCurrentCursor");
  Hook(cls, changeSel, ^id(IMP orig) {
    return ^BOOL(NSView* self) {
      if (RWHVShielded(self)) {
        return NO;
      }
      return ((BOOL (*)(id, SEL))orig)(self, changeSel);
    };
  });
}

static NSView* FindSubviewOfClass(NSView* root, NSString* cls, int depth) {
  if (!root || depth > 8) {
    return nil;
  }
  for (NSView* v in root.subviews) {
    if ([NSStringFromClass(v.class) isEqualToString:cls]) {
      return v;
    }
  }
  for (NSView* v in root.subviews) {
    NSView* r = FindSubviewOfClass(v, cls, depth + 1);
    if (r) {
      return r;
    }
  }
  return nil;
}

// MARK: - Host view

// The page's container: no next key view while it hides with the focus in it (HidingFocusedContainers).
@interface DewPageContainerView : NSView
@end

@implementation DewPageContainerView
- (NSView*)nextValidKeyView {
  return HidingFocusedContainers().count && SkipsKeySearch(self) ? nil : [super nextValidKeyView];
}

- (NSView*)previousValidKeyView {
  return HidingFocusedContainers().count && SkipsKeySearch(self) ? nil : [super previousValidKeyView];
}
@end

@interface DewHostView : NSView
@property(nonatomic, weak) DewBrowser* owner;
@end

@interface DewBrowser (HostView)
- (void)hostViewGeometryChanged;
- (NSView*)containerHeldFromLayout;
- (void)hostViewWindowChanged;
- (void)hostViewVisibilityChanged;
- (void)ghostContentChanged;
@end

@implementation DewHostView {
  NSMutableArray<NSView*>* _observedAncestors;
  __weak NSView* _maskHeld;  // the container whose mask keeps its top-left (`containerHeldFromLayout`), if any
}

- (instancetype)initWithFrame:(NSRect)frame {
  if ((self = [super initWithFrame:frame])) {
    self.wantsLayer = YES;
    self.layer.masksToBounds = YES;
    _observedAncestors = [NSMutableArray array];
  }
  return self;
}

- (BOOL)isOpaque {
  return NO;
}

- (void)setFrameSize:(NSSize)newSize {
  [super setFrameSize:newSize];
  [self.owner hostViewGeometryChanged];
}

// The page's frame changed (a layout pass: a shell motion's frame, a split divider, a window resize): its container
// isn't resized with it here. Resizing it resized the web contents, and Chromium's page view resized its surface and told
// the renderer, inside the root layout. `-[DewBrowser syncGeometry]` sizes it after
// that commit, once per pass, to the last frame (`scheduleGeometrySync`), just before the ghost window it sizes there too. What the frame shows doesn't change: the
// page's picture is drawn at the ghost's size (the window's compositor), and the ghost already followed after the commit;
// the ghost's resize, not this one, is what holds Chromium's next commit until it has drawn (`CATransactionCoordinator`,
// Chromium's window bridge only). The renderer hears of the new size that much later. The container keeps its top-left
// meanwhile; where it's smaller than the page, the host's background shows, as it does until the ghost's picture grows.
// The container's mask is read only here: it is set when the hold starts or ends, not twice per held resize.
- (void)resizeSubviewsWithOldSize:(NSSize)oldSize {
  NSView* held = [self.owner containerHeldFromLayout];
  if (_maskHeld && _maskHeld != held) {
    _maskHeld.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;  // as the container is made
    _maskHeld = nil;
  }
  if (held && _maskHeld != held) {
    held.autoresizingMask = NSViewMinYMargin;  // this view isn't flipped: a flexible bottom margin keeps its top
    _maskHeld = held;
  }
  [super resizeSubviewsWithOldSize:oldSize];
}

- (void)setFrameOrigin:(NSPoint)newOrigin {
  [super setFrameOrigin:newOrigin];
  [self.owner hostViewGeometryChanged];
}

- (void)viewWillMoveToWindow:(NSWindow*)newWindow {
  [self stopObservingAncestors];
  [super viewWillMoveToWindow:newWindow];
}

- (void)viewDidMoveToWindow {
  [super viewDidMoveToWindow];
  [self startObservingAncestors];
  [self.owner hostViewWindowChanged];
}

- (void)viewDidMoveToSuperview {
  [super viewDidMoveToSuperview];
  [self stopObservingAncestors];
  [self startObservingAncestors];
  [self.owner hostViewGeometryChanged];
}

- (void)viewDidHide {
  [super viewDidHide];
  [self.owner hostViewVisibilityChanged];
}

- (void)viewDidUnhide {
  [super viewDidUnhide];
  [self.owner hostViewVisibilityChanged];
}

// Any ancestor moving/resizing (sidebar resize, SwiftUI layout, split panes, scroll) moves us on screen.
- (void)startObservingAncestors {
  if (!self.window) {
    return;
  }
  NSNotificationCenter* nc = NSNotificationCenter.defaultCenter;
  for (NSView* v = self.superview; v; v = v.superview) {
    [_observedAncestors addObject:v];
    [nc addObserver:self selector:@selector(ancestorChanged:) name:NSViewFrameDidChangeNotification object:v];
    [nc addObserver:self selector:@selector(ancestorChanged:) name:NSViewBoundsDidChangeNotification object:v];
  }
}

- (void)stopObservingAncestors {
  NSNotificationCenter* nc = NSNotificationCenter.defaultCenter;
  for (NSView* v in _observedAncestors) {
    [nc removeObserver:self name:NSViewFrameDidChangeNotification object:v];
    [nc removeObserver:self name:NSViewBoundsDidChangeNotification object:v];
  }
  [_observedAncestors removeAllObjects];
}

- (void)ancestorChanged:(NSNotification*)note {
  [self.owner hostViewGeometryChanged];
}

- (void)dealloc {
  [self stopObservingAncestors];
}
@end

// MARK: - DewBrowser

namespace {
struct PendingPopup {
  __strong DewBrowser* child;
  DewDisposition disposition;
  __strong DewPopupFeatures* features;
};
}  // namespace

/// A frame's media session: its JSON as the helper's observer wrote it (never ""), and when it last started playing (a
/// counter; 0 while it never did).
struct MediaSessionFrame {
  std::string json;
  bool playing = false;
  uint64_t started = 0;
};

/// A `rendererProcessIDsWithCompletion:` waiting for its frames' answers.
struct ProcessQuery {
  std::set<int> pids;
  size_t pending = 0;
  void (^completion)(NSArray<NSNumber*>*) = nil;
};

namespace {
// Flat DevTools sessions Dew attached to a page for a client outside Dew (`dew cdp`), and the sessions each one
// attached in turn (its frames and workers): session id → the attached one's id. Read on whatever thread CEF delivers
// messages on, written there and on the main thread.
struct RoutedDevToolsSessions {
  std::mutex lock;
  std::map<std::string, std::string> roots;

  bool Empty() {
    std::lock_guard<std::mutex> guard(lock);
    return roots.empty();
  }
  std::string RootFor(const std::string& session) {
    std::lock_guard<std::mutex> guard(lock);
    auto it = roots.find(session);
    return it == roots.end() ? std::string() : it->second;
  }
  void Add(const std::string& session, const std::string& root) {
    std::lock_guard<std::mutex> guard(lock);
    roots[session] = root;
  }
  void Remove(const std::string& session) {
    std::lock_guard<std::mutex> guard(lock);
    roots.erase(session);
  }
  void RemoveRoot(const std::string& root) {
    std::lock_guard<std::mutex> guard(lock);
    for (auto it = roots.begin(); it != roots.end();) {
      it = it->second == root ? roots.erase(it) : std::next(it);
    }
  }
  void Clear() {
    std::lock_guard<std::mutex> guard(lock);
    roots.clear();
  }
};

// The top-level `sessionId` of a protocol message, without parsing the whole of it when it can: Chromium appends it as
// the message's last entry, so a screenshot's megabytes aren't read twice. Empty when the message has none.
std::string TopLevelSessionID(const char* message, size_t size) {
  static const char kKey[] = "\"sessionId\":\"";
  const size_t key = sizeof(kKey) - 1;
  // `…,"sessionId":"<id>"}`: a string right before the last brace is a top-level value (a nested one ends `"}}`).
  if (size > key + 2 && message[size - 1] == '}' && message[size - 2] == '"') {
    const size_t end = size - 2;
    const size_t floor = size > 256 ? size - 256 : 0;
    size_t start = end;
    while (start > floor && message[start - 1] != '"') {
      --start;
    }
    if (start >= floor + key && memcmp(message + start - key, kKey, key) == 0) {
      return std::string(message + start, end - start);
    }
  }
  if (!memmem(message, size, kKey, key)) {
    return std::string();
  }
  NSDictionary* d = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytesNoCopy:(void*)message length:size freeWhenDone:NO]
                                                    options:0
                                                      error:nil];
  NSString* sid = [d isKindOfClass:NSDictionary.class] ? d[@"sessionId"] : nil;
  return [sid isKindOfClass:NSString.class] ? ToStd(sid) : std::string();
}
}  // namespace
// A drag of one file over the page, as AppKit delivers it (tests): Chromium's WebContentsViewCocoa reads the dragged files
// from this pasteboard, and its web contents' GetDropData() is what chrome://extensions' drag install reads
// (developerPrivate.notifyDragInstallInProgress). DevTools' Input.dispatchDragEvent reaches the renderer only, without
// that drop data.
@interface DewTestDraggingInfo : NSObject <NSDraggingInfo>
@property(nonatomic, strong) NSPasteboard* pasteboard;
@property(nonatomic) NSPoint location;
@property(nonatomic, weak) NSWindow* window;
@end

@implementation DewTestDraggingInfo
@synthesize draggingFormation;
@synthesize animatesToDestination;
@synthesize numberOfValidItemsForDrop;
- (NSWindow*)draggingDestinationWindow { return self.window; }
- (NSDragOperation)draggingSourceOperationMask { return NSDragOperationCopy | NSDragOperationLink | NSDragOperationGeneric; }
- (NSPoint)draggingLocation { return self.location; }
- (NSPoint)draggedImageLocation { return self.location; }
- (NSImage*)draggedImage { return nil; }
- (NSPasteboard*)draggingPasteboard { return self.pasteboard; }
- (id)draggingSource { return nil; }
- (NSInteger)draggingSequenceNumber { return 4242; }
- (void)slideDraggedImageTo:(NSPoint)screenPoint {}
- (NSArray<NSString*>*)namesOfPromisedFilesDroppedAtDestination:(NSURL*)dropDestination { return @[]; }
- (void)enumerateDraggingItemsWithOptions:(NSDraggingItemEnumerationOptions)enumOpts
                                  forView:(NSView*)view
                                  classes:(NSArray<Class>*)classArray
                            searchOptions:(NSDictionary<NSPasteboardReadingOptionKey, id>*)searchOptions
                               usingBlock:(void (^)(NSDraggingItem*, NSInteger, BOOL*))block {}
- (NSSpringLoadingHighlight)springLoadingHighlight { return NSSpringLoadingHighlightNone; }
- (void)resetSpringLoading {}
@end

@implementation DewBrowser {
  id _testDraggingInfo;    // testDragFileOverPage: (tests)
  NSView* _testDragView;
  __weak DewEngineCore* _engine;
  CefRefPtr<CefRequestContext> _requestContext;
  CefRefPtr<Client> _client;
  CefRefPtr<BrowserViewDelegate> _bvDelegate;
  CefRefPtr<CefBrowserView> _browserView;
  CefRefPtr<CefWindow> _ghostWindow;
  CefRefPtr<CefBrowser> _cefBrowser;
  CefRefPtr<CefRegistration> _devToolsRegistration;
  NSWindow* _ghostNSWindow;
  NSWindow* _parentWindow;  // window the ghost is currently a child of
  DewHostView* _hostView;
  NSView* _container;
  NSView* _compositorView;
  NSView* _webContentsView;
  NSColor* _backgroundColor;
  BOOL _internal;
  // Web Store installs whose call went on to Chrome, which asks Dew itself (patch 0032): id → the page's icon and manifest.
  NSMutableDictionary<NSString*, NSDictionary*>* _storeInstallsAsked;
  BOOL _active;   // visible (contract setVisible)
  BOOL _current;  // activate()d: Chrome's last-active browser
  BOOL _ignoresMouseMoves;
  BOOL _capCamera, _capMic, _capScreen;
  DewMediaKinds _grantedMedia;
  NSString* _contentMIMEType;
  NSURL* _hoverURL;
  NSSize _autoSize;
  BOOL _closed;
  NSString* _lastInstallDialogResult;
  // Patch 0026: the renderer's last report of its native form signal (DEW_MSG_NATIVE_FORM_SIGNAL), for diagnostics.
  NSString* _nativeFormSignalRenderer;
  BOOL _ghostShownForInstallDialog;  // ordered in by -showGhostForInstallDialogIfNeeded, until its dialog is gone
  BOOL _lastInstallDialogClickThrough;  // the dialog still ignored the mouse at every press
  void (^_endInstallDialogSearch)(void);  // set while an acceptor searches: no dialog is coming (the page's call ended)
  id _hostOcclusionObserver;  // NSArray of notification observers on the host window
  BOOL _awaitingHostVisible;
  BOOL _loggedOversize;
  BOOL _topSampleInFlight;
  NSUInteger _topColorSampleCount;
  NSUInteger _pageColorReportCount;
  NSUInteger _documentGeneration;
  NSTimeInterval _lastTopSampleTime;
  DewTopEdge* _topEdge;
  NSURL* _documentURL;
  NSURL* _topEdgePageURL;  // the main frame's committed URL when the accepted measurement was captured
  NSUInteger _topEdgeSampleSerial;  // counts accepted measurements (colour reports alone don't)
  // The page's colours when the last measurement was accepted (the look remembered for `_topEdgePageURL`).
  NSColor* _topEdgeSampleTopColor;
  NSColor* _topEdgeSampleThemeColor;
  NSColor* _topEdgeSampleBackgroundColor;
  BOOL _pageScrolledFromTop;  // from the renderer: the page's top colour is sampled only at the top of the document
  // From the renderer while scrolled from the top: what's under the top bar (its layout's colour there), or what was
  // under it at the top (`_underBarTop`); neither: unknown.
  NSColor* _underBarColor;
  BOOL _underBarTop;
  // The renderer's key of what's under the bar at the top (its colour, or what styles can't tell), and the one the
  // accepted capture was taken with: scrolled, the same key under the bar means the accepted look is still what's there.
  NSString* _topKey;
  NSString* _acceptedTopKey;
  BOOL _topEdgeProvisional;  // the accepted capture saw only the window's default background while the page was loading
  BOOL _pageBackgroundDefault;  // the reported background is the default canvas (the page sets none)
  BOOL _scrollStateKnown;     // the document has said whether it's at its top (nothing is sampled before)
  BOOL _pageScrollSettled;    // the renderer: no scroll of a top-moving scroller lately (and two stable frames)
  NSUInteger _scrollSettles;  // scrolls that ended (settled after moving), counted for the comeback pictures
  BOOL _topDirty;             // the renderer: something at the page's top changed; its new signature is on the way
  NSTimeInterval _topDirtyAt;
  NSTimeInterval _lastDirtyAt, _topChurnSince;  // changes at the top arriving without a pause since then
  double _topChurnInterval;                      // seconds between captures while the top churns (the backoff)
  NSUInteger _topSampleBackoffs;                 // times the backoff lengthened that wait (diagnostics)
  NSUInteger _churnEndCheck;
  // Bumped by anything that makes a capture under way stale: scrolling, reaching or leaving the top, the top changing,
  // a resize or zoom. Checked at a capture's completion and again after the grace.
  NSUInteger _activityGeneration;
  BOOL _topSampleWanted;             // a measurement is due; kept through deferrals and discarded captures
  NSTimeInterval _topSampleNotBefore;  // uptime: a requester's own delay (a first paint, a page shown again)
  NSUInteger _topSamplePump;         // the one pending readiness deadline
  NSUInteger _topSampleFailures;     // failed / unpainted captures in a row (bounded retries)
  NSString* _topSignature;           // the renderer's latest signature of what's under the page's top edge
  BOOL _topReusable;
  NSString* _acceptedSignature;      // the signature at the start of the last accepted capture, with its look
  BOOL _acceptedReusable;
  NSTimeInterval _acceptedAt;
  CGFloat _acceptedBacking;
  double _acceptedGutter;
  NSUInteger _topSampleRefresh;      // the pending verification of an accepted measurement
  NSUInteger _topSampleReuses, _topSampleInputDeferrals, _topSampleProtectedHolds, _topSampleMotionHolds;
  NSUInteger _focusReleasedOnHide;     // hidden with the keyboard focus in it: AppKit gave it to the window in the hide
  NSUInteger _focusReleasedAfterHide;  // hidden with it: AppKit left it inside, Dew gave it to the window after
  BOOL _topEdgeSampled;
  CGFloat _topEdgeWidth;  // host width (pt) the current measurement was captured at
  double _topEdgeZoom;     // and zoom level
  CGFloat _lastHostWidth;
  NSTimeInterval _lastWidthChangeTime;
  NSUInteger _topSampleGeometryRetries;  // since the last accepted capture (bounded: no perpetual retry loop)
  double _lastTopSampleSurfaceWidth, _lastTopSampleExpectedWidth;  // device px, for diagnostics
  double _scrollbarGutter;  // classic scrollbar's width in CSS px (negative: on the left), from the renderer
  NSUInteger _topEdgeSettleCount;
  NSUInteger _topSampleGeometryDiscards;
  NSUInteger _topSampleScrollDiscards;
  double _topStripAnalysisMicros;  // off-main decode + analysis, cumulative
  // The page's last picture (a small JPEG made off the main thread from the top-colour captures) and its address: kept
  // after a crash, shown behind the crash card's frost (`lastPictureData`).
  NSData* _lastPictureData;
  NSURL* _lastPictureURL;
  NSUInteger _pagePictureCount;
  double _pagePictureMicros;  // off-main, cumulative
  NSUInteger _unresponsiveReports;
  // Dew's own "not responding" watch (Chromium's hang monitor drops its report while a DevTools session is attached
  // to the page, `WebContentsImpl::ShouldIgnoreUnresponsiveRenderer`, and every page here has one: the top colour's
  // captures). After a person's click or key press for the shown page its main frame is asked to answer ("dew.ping");
  // no answer within kUnresponsiveDelay and the page is reported stuck.
  int _pingID;                // the question waiting for its answer (0: none)
  NSUInteger _pingDeadline;   // bumped to call off the pending deadline
  BOOL _awaitingHangAnswer;   // reported stuck and the app hasn't answered (Wait / Reload) yet
  BOOL _toldUnresponsive;     // the delegate heard "stuck" and not "responsive" since
  int _mainRendererPID;       // the main frame's renderer, from its last answer ("dew.ping", "dew.content")
  std::string _mainRendererFrame;  // ...and the main frame it came from (`currentMainRendererPID`)
  BOOL _pingScheduled;        // a question goes out shortly, once the input has reached the page
  BOOL _inputSincePing;       // input came while a question was out: asked again once its answer is back
  CefRefPtr<CefUnresponsiveProcessCallback> _cefHangCallback;  // Chromium's own report, when it comes
  double _topEdgeMeasureMicros;    // of which the column measurement
  NSInteger _fillCorrections;
  BOOL _foreignWindow;  // lives in a Chrome-created (adopted) window, not our own CefWindow
  BOOL _foreignWindowKnown;
  BOOL _foreignWindowIsPopup;
  void (^_foreignWindowKnownBlock)(void);
  NSSet<NSValue*>* _popupWindowsBefore;  // popup of a Chrome-created tab: windows that existed before its window
  double _popupAwaitSinceMs;
  BOOL _fillScheduled;
  BOOL _geometrySyncScheduled;
  NSMutableArray* _fillObservers;
  /// The find session's text and case (`find:`), until `stopFinding`.
  NSString* _findSession;
  BOOL _findSessionMatchCase;
  BOOL _closeRequestedByApp;
  BOOL _pendingClose;
  BOOL _pendingCloseForce;
  BOOL _ghostVisible;
  BOOL _wantsFocus;
  BOOL _hasFocus;
  NSRect _lastGhostFrame;
  NSInteger _reattachCount;
  NSInteger _reparentAttempts;
  double _createdAtMs;
  double _reparentedAtMs;
  NSMutableArray<void (^)(void)>* _afterCreate;
  std::map<int, PendingPopup> _pendingPopups;
  std::map<int, DevToolsCallback> _devToolsCallbacks;
  std::shared_ptr<RoutedDevToolsSessions> _routedSessions;
  NSMutableDictionary<NSString*, void (^)(NSData*)>* _routedSessionHandlers;
  int _nextDevToolsId;
  double _devToolsTimeout;
  std::set<std::string> _editableFrames;
  int _nextProcessQuery;
  std::map<int, ProcessQuery> _processQueries;
  std::map<std::string, std::array<bool, 4>> _mediaFrames;  // frame id -> audible, hasVideo, inPiP, protected video
  std::map<std::string, MediaSessionFrame> _mediaSessionFrames;
  uint64_t _mediaSessionStarts;
  std::string _mediaSessionFrame;  // the frame whose session is reported ("" for none)
  BOOL _mediaSessionPlaying, _mediaSessionCanGoNext, _mediaSessionCanGoPrevious, _mediaSessionHasVideo;
  NSString* _mediaSessionTitle;
  NSString* _mediaSessionArtist;
  NSString* _mediaSessionDocument;  // the reporting document's id: its buttons are for that document only
  BOOL _docPiP;
  DewStateFields _pendingFields;
  BOOL _flushScheduled;
  NSURL* _faviconURLFetched;
  uint64_t _findRequestId;
  NSInteger _pendingZoomSet;
  // State
  NSURL* _url;
  BOOL _keepsLoadedURL;  // made blank after a `loadURL:`: its first about:blank isn't the address
  NSString* _title;
  BOOL _isLoading;
  double _progress;
  BOOL _canGoBack, _canGoForward;
  NSURL* _faviconURL;
  BOOL _isAudible, _isMuted, _isFullscreen;
  NSColor* _themeColor;
  NSColor* _pageTopColor;
  NSColor* _pageBackgroundColor;
  /// The canvas colour the page last reported (`updateHostBackground`), and the document it came from.
  NSColor* _canvasColor;
  NSUInteger _canvasColorDocument;
  /// The colour observer's id of the document whose reports are taken: the first one accepted since the main frame's
  /// load start (DEW_MSG_COLORS); nil until then.
  NSString* _colorDocument;
  double _zoomLevel;
  BOOL _isCrashed;
  // Freed in place (patch 0009, -discard) and not loading again yet: no document, the history kept.
  BOOL _discarded;
  BOOL _chromeMadeFirstPage;  // a tab Chrome made, before its first page is decided (`isChromeMadeFirstPage`)
  BOOL _openedForChromeNewTabPage;  // a tab Chrome made on a New Tab page, about:blank since and going nowhere else
  // Freed because its renderer was evicted for memory (CEF 158's TS_EVICTED_FOR_MEMORY) while hidden: shown again, it
  // reloads its entry (the contents' renderer is gone, so a load-if-needed alone wouldn't).
  BOOL _evictedForMemory;
  BOOL _evictReloadAsked;  // that reload was asked since the page was last hidden: asked once per show
  int _popupsInPageHold;  // patch 0011's hold while popups are drawn in the page, 0 when none
  // Freed in place and no document committed since (its reload commits at the next main-frame load start, or fails):
  // what's on screen is the empty document content left there, so nothing is measured or taken from it.
  BOOL _awaitingDocument;
  NSInteger _errorCode;
  NSString* _errorDescription;
  NSURL* _failedURL;
  /// The main frame's document of the moment for the main-content signal: bumped at every main-frame commit, failure
  /// and renderer exit, so a renderer's reply about an earlier document (DEW_MSG_CONTENT) is dropped.
  NSUInteger _contentGeneration;
  NSDate* _mainContentLoadedAt;
  NSDate* _navigationPendingSince;
  NSURL* _pendingNavigationURL;
  /// The last main-frame navigation (or its last redirect) was sent with POST; kept after it ends, for its failure.
  BOOL _lastNavigationIsPost;
  BOOL _failedLoadWasPost;
  NSInteger _loadFailureCount;
  BOOL _hasVideo, _isInPictureInPicture, _isSecure, _isEditableFocused;
  NSTimeInterval _extensionLeaseTypedAt;  // `leaseExtensionsTyping:`
  NSTimeInterval _personInputAt;          // the last click or key into this page (`notePersonInput`)
  NSUInteger _scriptedFocusLeaseDocument;  // _documentGeneration + 1 once a focus without input leased (once a document)
  BOOL _hasProtectedVideo;
  NSMutableArray<DewPermissionRequest*>* _pendingPermissions;
  // The JS dialog the app is showing for this page, until answered (weak: dropping it unanswered cancels it).
  __weak DewJSDialogRequest* _pendingJSDialog;
  // Camera / microphone requests not answered yet (the person, or macOS after them): refused when the page closes.
  // CEF's callback holds the browser, which holds its request context — a private page's profile.
  NSHashTable<DewPromptRequest*>* _pendingMediaPrompts;
  NSArray<NSString*>* _lastContextMenu;
  void (^_devToolsEventHandler)(NSString*, NSString*);
  NSString* _pendingFileChooserPath;
  BOOL _autoResize;
  NSEdgeInsets _insets;  // web contents inset within the ghost window (Chrome-UI windows adopted from Chrome)
  NSEdgeInsets _firstInsets;  // as first measured (all 0 with patch 0019)
  CGFloat _maxInsetTop;       // the largest top inset seen (0 with patch 0019)
  BOOL _settingGhostFrame;  // syncGeometry is moving the ghost: not Chrome resizing its window
  BOOL _ghostMoveHeld;  // syncGeometry kept the ghost's place while its window's shell slides (`setGhostMovesHeld`)
  BOOL _ghostDetachScheduled;  // the ghost is ordered out after this pass's commit (`scheduleGhostDetach`)
  // A Chrome-created window as Chrome laid it out, before Dew sized it (`syncGeometry`): its content area when it was
  // claimed or Chrome resized it, and its web contents' size when first seen there. Zero until known.
  NSSize _chromeContentSize;
  NSSize _chromeWebContentsSize;
  BOOL _ghostSizedByDew;
  BOOL _foreignInsetsMeasured;
  BOOL _followingForeignLayout;
  BOOL _foreignLayoutRecheck;  // a layout came while the ghost wasn't in step: look again after the next geometry sync
  double _foreignLayoutBurstStartMs;
  NSInteger _foreignLayoutBurst;
  NSInteger _foreignLayoutRateLimited;    // seconds that hit the limit
  BOOL _foreignLayoutDeferred;            // this second's look-again is scheduled
  NSMutableDictionary<NSString*, NSNumber*>* _chromeUIWindows;  // child windows in the hidden UI: kept / bubble / overlay
  NSInteger _foreignInsetUpdates;
  NSSize _autoResizeMin, _autoResizeMax;
  NSString* _contextAutoSelect;
  BOOL _contextAutoSelectArmed;
}

- (instancetype)initWithEngine:(DewEngineCore*)engine
                   profileKind:(DewProfileKind)kind
                     profileID:(NSString*)profileID
                requestContext:(CefRefPtr<CefRequestContext>)requestContext
               backgroundColor:(NSColor*)backgroundColor
                        active:(BOOL)active
                      internal:(BOOL)internal {
  if ((self = [super init])) {
    _engine = engine;
    _handleIdentifier = [engine nextHandleIdentifier];
    _profileKind = kind;
    _profileIdentifier = [profileID copy];
    _requestContext = requestContext;
    _backgroundColor = backgroundColor ?: NSColor.whiteColor;
    _active = active;
    _internal = internal;
    _title = @"";
    _afterCreate = [NSMutableArray array];
    _pendingPermissions = [NSMutableArray array];
    _pendingMediaPrompts = [NSHashTable weakObjectsHashTable];
    _client = new Client(self);
    _bvDelegate = new BrowserViewDelegate(self);
    [LiveBrowsers() addObject:self];
    _hostView = [[DewHostView alloc] initWithFrame:NSMakeRect(0, 0, 800, 600)];
    _hostView.owner = self;
    _hostView.layer.backgroundColor = [_backgroundColor colorUsingColorSpace:NSColorSpace.sRGBColorSpace].CGColor;
    _hostView.autoresizesSubviews = YES;
    _container = [[DewPageContainerView alloc] initWithFrame:_hostView.bounds];
    _container.wantsLayer = YES;
    _container.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    _container.hidden = !active;
    [_hostView addSubview:_container];
    _createdAtMs = NowMs();
    _devToolsTimeout = 20.0;
    _routedSessions = std::make_shared<RoutedDevToolsSessions>();
    _routedSessionHandlers = [NSMutableDictionary dictionary];
  }
  return self;
}

- (void)dealloc {
  Log("DewBrowser %ld dealloc", (long)_handleIdentifier);
}

// MARK: Accessors

- (NSView*)hostView {
  return _hostView;
}
- (NSInteger)cefIdentifier {
  return _cefBrowser ? _cefBrowser->GetIdentifier() : 0;
}
- (BOOL)isInternal {
  return _internal;
}
- (NSString*)requestContextPath {
  if (!_cefBrowser) {
    return nil;
  }
  CefRefPtr<CefRequestContext> context = _cefBrowser->GetHost()->GetRequestContext();
  return context ? ToNS(context->GetCachePath()) : nil;
}
- (CefRefPtr<Client>)client {
  return _client;
}
- (CefRefPtr<CefBrowser>)cefBrowser {
  return _cefBrowser;
}
- (CefRefPtr<BrowserViewDelegate>)browserViewDelegate {
  return _bvDelegate;
}
- (DewEngineCore*)engine {
  return _engine;
}
- (NSColor*)backgroundColor {
  return _backgroundColor;
}

/// What shows behind Chromium's content where it hasn't drawn yet: a page made larger (the sidebar hiding, focus mode
/// on) is resized at once, and the strip it grows by shows the host until Chromium paints it, a frame or two later on
/// a busy page. That strip takes the page's canvas as it last reported it (its root's background, else body's, over the
/// default canvas: what its edge shows), not the browser's default (white: a white flash on a dark page). A new
/// document keeps the last page's until it reports its own; one that reports none (about:blank, chrome://, extension
/// pages) has the default from shortly after it has loaded (`onLoadEndMainFrame`).
- (void)updateHostBackground {
  NSColor* base = [_backgroundColor colorUsingColorSpace:NSColorSpace.sRGBColorSpace] ?: NSColor.whiteColor;
  NSColor* canvas = [_canvasColor colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
  CGColorRef color = (canvas.alphaComponent >= 1 ? canvas : base).CGColor;
  CALayer* layer = _hostView.layer;
  if (!layer || (layer.backgroundColor && CGColorEqualToColor(layer.backgroundColor, color))) {
    return;
  }
  layer.backgroundColor = color;  // a view's own layer: no implicit animation
}
// A stand-in reports the address it stands in for (`DewBlockedPages.h`), here and in the other addresses below.
- (NSURL*)url {
  return DewBlockedPageShownURL(_url);
}
- (NSString*)title {
  return DewBlockedPageShownTitle(_title);
}
- (BOOL)isLoading {
  return _isLoading;
}
- (double)progress {
  return _progress;
}
- (BOOL)canGoBack {
  return _canGoBack;
}
- (BOOL)canGoForward {
  return _canGoForward;
}
- (NSURL*)faviconURL {
  return _faviconURL;
}
- (BOOL)isAudible {
  return _isAudible;
}
- (BOOL)isMuted {
  return _isMuted;
}
- (BOOL)isFullscreen {
  return _isFullscreen;
}
- (NSColor*)themeColor {
  return _themeColor;
}
// The sampled top only: the order is sampled top → theme colour → background (and the background is never
// an accent candidate), so the background is reported separately rather than standing in for the sample.
- (NSColor*)pageTopColor {
  return _pageTopColor;
}
- (DewTopEdge*)topEdge {
  return _topEdge;
}
- (BOOL)topEdgeSampled {
  return _topEdgeSampled;
}
- (NSURL*)documentURL {
  return DewBlockedPageShownURL(_documentURL);
}
- (NSURL*)topEdgePageURL {
  return _topEdgePageURL;
}
- (NSUInteger)topEdgeSampleSerial {
  return _topEdgeSampleSerial;
}
- (NSColor*)topEdgeSampleTopColor {
  return _topEdgeSampleTopColor;
}
- (NSColor*)topEdgeSampleThemeColor {
  return _topEdgeSampleThemeColor;
}
- (NSColor*)topEdgeSampleBackgroundColor {
  return _topEdgeSampleBackgroundColor;
}
- (NSUInteger)scrollSettles {
  return _scrollSettles;
}

- (BOOL)pageScrolledFromTop {
  return _pageScrolledFromTop;
}
- (NSColor*)underBarColor {
  return _underBarColor;
}
- (BOOL)pageBackgroundIsDefault {
  return _pageBackgroundDefault;
}
- (BOOL)topEdgeIsProvisional {
  return _topEdgeProvisional;
}
- (BOOL)underBarShowsTop {
  return _underBarTop;
}
- (NSColor*)pageBackgroundColor {
  return _pageBackgroundColor;
}
- (double)zoomLevel {
  return _zoomLevel;
}
- (BOOL)isCrashed {
  return _isCrashed;
}
- (BOOL)isDiscarded {
  return _discarded;
}
- (NSInteger)errorCode {
  return _errorCode;
}
- (NSString*)errorDescription {
  return _errorDescription;
}
- (NSURL*)failedURL {
  return DewBlockedPageShownURL(_failedURL);
}
- (NSDate*)mainContentLoadedAt {
  return _mainContentLoadedAt;
}
- (NSDate*)navigationPendingSince {
  return _navigationPendingSince;
}
- (NSURL*)pendingNavigationURL {
  return _navigationPendingSince ? DewBlockedPageShownURL(_pendingNavigationURL) : nil;
}
- (BOOL)failedLoadWasPost {
  return _errorCode != 0 && _failedLoadWasPost;
}
- (NSInteger)loadFailureCount {
  return _loadFailureCount;
}
- (BOOL)hasVideo {
  return _hasVideo;
}
- (BOOL)hasProtectedVideo {
  return _hasProtectedVideo;
}
- (BOOL)isInPictureInPicture {
  return _isInPictureInPicture || _docPiP;
}
- (BOOL)hasMediaSession {
  return !_mediaSessionFrame.empty();
}
- (BOOL)mediaSessionPlaying {
  return _mediaSessionPlaying;
}
- (NSString*)mediaSessionTitle {
  return _mediaSessionTitle ?: @"";
}
- (NSString*)mediaSessionArtist {
  return _mediaSessionArtist ?: @"";
}
- (BOOL)mediaSessionCanGoNext {
  return _mediaSessionCanGoNext;
}
- (BOOL)mediaSessionCanGoPrevious {
  return _mediaSessionCanGoPrevious;
}
- (BOOL)mediaSessionHasVideo {
  return _mediaSessionHasVideo;
}
- (BOOL)isSecure {
  return _isSecure;
}
- (BOOL)isEditableFocused {
  return _isEditableFocused;
}
- (BOOL)isVisible {
  return _active;
}
- (BOOL)isActive {
  return _current;
}
- (BOOL)ignoresMouseMoves {
  return _ignoresMouseMoves;
}
- (BOOL)isCapturingCamera {
  return _capCamera;
}
- (BOOL)isCapturingMicrophone {
  return _capMic;
}
- (BOOL)isCapturingScreen {
  return _capScreen;
}
- (NSString*)contentMIMEType {
  return _contentMIMEType;
}
- (NSSize)autoSize {
  return _autoSize;
}
- (BOOL)isClosed {
  return _closed;
}

// MARK: Creation

- (CefRect)initialGhostBounds {
  NSRect screen = NSScreen.mainScreen.visibleFrame;
  NSSize size = _hostView.bounds.size;
  if (size.width < 50 || size.height < 50) {
    size = NSMakeSize(MIN(1280, screen.size.width), MIN(800, screen.size.height));
  }
  // Views uses top-left screen coordinates; the ghost is never visible before being attached anyway.
  return CefRect(0, 0, (int)size.width, (int)size.height);
}

- (CefBrowserSettings)browserSettings {
  CefBrowserSettings settings;
  NSColor* c = [_backgroundColor colorUsingColorSpace:NSColorSpace.sRGBColorSpace] ?: NSColor.whiteColor;
  settings.background_color = CefColorSetARGB(255, (int)(c.redComponent * 255), (int)(c.greenComponent * 255),
                                              (int)(c.blueComponent * 255));
  if (!getenv("DEW_ENGINE_PLAIN_SETTINGS")) {
    settings.chrome_status_bubble = STATE_DISABLED;
    settings.chrome_zoom_bubble = STATE_DISABLED;
  }
  return settings;
}

// Read as Chromium reads the address: whitespace trimmed, view-source: off, any case and escapes.
static bool ParsedAddress(NSURL* url, NSString** scheme, NSString** host, NSString** path) {
  NSString* address = [url.absoluteString stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  while ([address.lowercaseString hasPrefix:@"view-source:"]) {
    address = [address substringFromIndex:12];
  }
  CefURLParts parts;
  if (!address.length || !CefParseURL(ToStd(address), parts)) {
    return false;
  }
  *scheme = ToNS(CefString(&parts.scheme)).lowercaseString ?: @"";
  *host = ToNS(CefString(&parts.host)).lowercaseString ?: @"";
  *path = ToNS(CefString(&parts.path)) ?: @"";
  return true;
}

namespace dew {

NSURL* BlockedPageStandIn(NSURL* url) {
  NSString *scheme, *host, *path;
  if (!url || !ParsedAddress(url, &scheme, &host, &path) || !DewBlockedPageNeedsStandIn(scheme, host, path)) {
    return nil;
  }
  return [NSURL URLWithString:DewBlockedPageStandInAddress(url.absoluteString)];
}

bool IsEngineNewTabPage(NSURL* url) {
  NSString *scheme, *host, *path;
  return url && ParsedAddress(url, &scheme, &host, &path) && DewIsEngineNewTabPage(scheme, host);
}

}  // namespace dew

// Dew's own loads open an address's stand-in in its place (`DewBlockedPages.h`); anything else as it is.
static NSURL* WithStandIn(NSURL* url) {
  NSURL* standIn = BlockedPageStandIn(url);
  if (!standIn) {
    return url;
  }
  Log("blocked page: %s opened as its stand-in", ToStd(url.absoluteString).c_str());
  return standIn;
}

- (void)createWithURL:(NSURL*)url extraInfo:(CefRefPtr<CefDictionaryValue>)extraInfo {
  DewPumpNoteActivity();  // a browser is created: the message pump keeps its busy bound for 2 s (DewPumpBound.h)
  url = url ? WithStandIn(url) : nil;
  std::string u = url ? ToStd(url.absoluteString) : std::string("about:blank");
  if (url) {
    _url = url;
  } else if (_url) {
    _keepsLoadedURL = YES;  // made blank: keeps the address a `loadURL:` before it set (a browser made after the commit)
  }
  _browserView = CefBrowserView::CreateBrowserView(_client, u, [self browserSettings], extraInfo, _requestContext,
                                                   _bvDelegate);
  CefWindow::CreateTopLevelWindow(new GhostWindowDelegate(self, _browserView, [self initialGhostBounds]));
  if (!_cefBrowser && _browserView) {
    if (CefRefPtr<CefBrowser> b = _browserView->GetBrowser()) {
      [self onAfterCreated:b];
    }
  }
}

- (void)adoptPopupBrowserView:(CefRefPtr<CefBrowserView>)browserView {
  _browserView = browserView;
  CefWindow::CreateTopLevelWindow(new GhostWindowDelegate(self, _browserView, [self initialGhostBounds]));
  if (!_cefBrowser) {
    if (CefRefPtr<CefBrowser> b = _browserView->GetBrowser()) {
      [self onAfterCreated:b];
    }
  }
  DewBrowser* opener = self.opener;
  __weak DewBrowser* weakSelf = self;
  // Deferred attach: hand control back to Chromium before the app mutates its model.
  dispatch_async(dispatch_get_main_queue(), ^{
    DewBrowser* child = weakSelf;
    if (child && !child.isClosed) {
      [opener popupChildReady:child];
    }
  });
}

- (void)adoptForeignBrowser:(CefRefPtr<CefBrowser>)browser {
  // Chrome created this browser in its own (Chrome UI) window. Reparent that window's content like a ghost. The
  // window usually doesn't exist yet: claim it when Chrome first shows it (window hooks, see IsOrClaimGhost), with a
  // polling fallback.
  _cefBrowser = browser;
  _chromeMadeFirstPage = YES;
  [self beginForeignWindowAdoption];
  [self registerDevToolsObserver];
  [self runAfterCreate];
}

- (BOOL)isChromeMadeFirstPage {
  return _chromeMadeFirstPage;
}

- (void)replaceChromeMadePage {
  CefRefPtr<CefBrowser> b = _cefBrowser;
  if (!b) {
    return;
  }
  NSURL* url = nil;
  if (CefRefPtr<CefNavigationEntry> e = b->GetHost()->GetVisibleNavigationEntry()) {
    url = e->IsValid() ? ToURL(e->GetURL()) : nil;
  }
  if (!url && b->GetMainFrame()) {
    url = ToURL(b->GetMainFrame()->GetURL());
  }
  if (!url.absoluteString.length) {
    return;  // no first page yet: its first navigation decides (`OnBeforeBrowse`)
  }
  _chromeMadeFirstPage = NO;
  if (IsEngineNewTabPage(url)) {
    [self openBlankForChromeNewTabPage];
  } else if (BlockedPageStandIn(url)) {
    [self loadURL:url];
  }
}

- (void)openBlankForChromeNewTabPage {
  Log("Chrome-made tab %ld on a New Tab page: opens about:blank", (long)self.handleIdentifier);
  _openedForChromeNewTabPage = YES;
  [self loadURL:[NSURL URLWithString:@"about:blank"]];
}

- (BOOL)openedForChromeNewTabPage {
  return _openedForChromeNewTabPage;
}

- (BOOL)hasForeignWindow {
  return _foreignWindow;
}

- (BOOL)foreignWindowIsPopup {
  return _foreignWindowIsPopup;
}

- (void)whenForeignWindowKnown:(void (^)(void))block {
  if (_foreignWindowKnown) {
    block();
  } else {
    _foreignWindowKnownBlock = [block copy];
  }
}

- (void)foreignWindowBecameKnown {
  _foreignWindowKnown = YES;
  void (^block)(void) = _foreignWindowKnownBlock;
  _foreignWindowKnownBlock = nil;
  if (block) {
    block();
  }
}

// An extension's popup window: the size it asked to be shown at, as `autoSize` (the app's `preferredContentSize`).
// YES when that's a new size (the app was told).
- (BOOL)reportForeignPopupSize:(NSSize)size {
  size = NSMakeSize(round(size.width), round(size.height));
  if (size.width < 1 || size.height < 1) {
    return NO;
  }
  if (NSEqualSizes(size, _autoSize)) {
    return NO;
  }
  Log("browser %ld: extension popup window asks for %.0fx%.0f", (long)_handleIdentifier, size.width, size.height);
  _autoSize = size;
  [self notify:DewStateFieldPreferredSize];
  return YES;
}

// Chromium set its window's frame (the hook above): once the popup is in Dew, that's the extension resizing (or moving)
// it. A new size goes to the app, whose card then resizes, and the host view's resize puts the window back over it at
// that size: put back now, Chrome would see new → old → new (a relayout, and `windows.onBoundsChanged` with the old
// size an extension might answer). In case the card doesn't change (already at its limit), it's put back a little later
// anyway, a no-op once the card's resize has done it. A move or the same size: put back now.
- (void)foreignWindowSetFrame:(NSRect)frame {
  if (_closed || !_foreignWindow || _settingGhostFrame || !_ghostNSWindow) {
    return;
  }
  if (_reparentedAtMs == 0) {
    // Still Chrome's window: its content area as Chrome lays it out (adoption's fallback before the web contents show).
    if (!_ghostSizedByDew) {
      _chromeContentSize = [_ghostNSWindow contentRectForFrameRect:frame].size;
    }
    return;
  }
  if (!_foreignWindowIsPopup) {
    return;
  }
  NSSize content = [_ghostNSWindow contentRectForFrameRect:frame].size;
  BOOL resized = [self reportForeignPopupSize:NSMakeSize(content.width - _insets.left - _insets.right,
                                                         content.height - _insets.top - _insets.bottom)];
  __weak DewBrowser* weakSelf = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (resized ? 400 : 0) * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
    [weakSelf syncGeometry];
  });
}

- (void)beginForeignWindowAdoption {
  _foreignWindow = YES;
  if (!getenv("DEW_ENGINE_NO_EARLY_ADOPT")) {  // kill switch: adopt only by polling (window shown by Chrome first)
    if (Class widgetWindow = NSClassFromString(@"NativeWidgetMacNSWindow")) {
      InstallGhostWindowHooks(widgetWindow);
    }
    [PendingForeignAdoptions() addObject:self];
  }
  [self adoptForeignWindowAttempt:0];
}

- (BOOL)isViewsHosted {
  return _browserView != nullptr;
}

- (BOOL)claimForeignWindow:(NSWindow*)w {
  if (_closed || !_cefBrowser || _ghostNSWindow) {
    [PendingForeignAdoptions() removeObject:self];
    return NO;
  }
  NSView* handle = CAST_CEF_WINDOW_HANDLE_TO_NSVIEW(_cefBrowser->GetHost()->GetWindowHandle());
  if (handle.window != w) {
    // A popup's Chrome window is created and shown before its WebContents is inserted (CEF AddNewContents), so it
    // can't be matched by the browser's view yet: take the first new, empty, top-level Chromium widget window.
    if (!_popupWindowsBefore || [_popupWindowsBefore containsObject:[NSValue valueWithNonretainedObject:w]] ||
        w.parentWindow || w.isVisible || ![NSStringFromClass(w.class) containsString:@"NativeWidget"] ||
        FindSubviewOfClass(w.contentView, @"WebContentsViewCocoa", 0) || NowMs() - _popupAwaitSinceMs > 3000) {
      return NO;
    }
  }
  _popupWindowsBefore = nil;
  // Called from inside Chromium's show / activate: make it a ghost now (never key, transparent, ignores the mouse),
  // reparent on the next turn, once Chromium has finished showing (and laying out) the window.
  [PendingForeignAdoptions() removeObject:self];
  [self configureGhostNSWindow:w];
  _chromeContentSize = [w contentRectForFrameRect:w.frame].size;  // Chrome's bounds: it's being shown at them
  Log("adoptForeignBrowser: window=%s claimed when Chrome showed it (visible=%d key=%d)", NSStringFromClass(w.class).UTF8String,
      w.isVisible, w.isKeyWindow);
  __weak DewBrowser* weakSelf = self;
  void (^adopt)(void) = ^{
    DewBrowser* s = weakSelf;
    if (s && !s->_closed && s->_ghostNSWindow == w) {
      [s adoptForeignWindow:w how:@"reparenting the claimed window"];
    }
  };
  // Self-test knob: a main thread busy with Chromium's work for this long after the show (a reported case: 65 ms),
  // so the page's own reparenting (commit, renderer ready) comes first.
  if (const char* delay = getenv("DEW_ENGINE_TEST_ADOPT_DELAY_MS")) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)atoi(delay) * NSEC_PER_MSEC), dispatch_get_main_queue(), adopt);
  } else {
    dispatch_async(dispatch_get_main_queue(), adopt);
  }
  return YES;
}

// At OnAfterCreated the browser's view is usually not in its Chrome window yet: retry until it is (≤ 5 s).
- (void)adoptForeignWindowAttempt:(int)attempt {
  if (_closed || !_cefBrowser || _ghostNSWindow) {
    return;
  }
  NSView* handle = CAST_CEF_WINDOW_HANDLE_TO_NSVIEW(_cefBrowser->GetHost()->GetWindowHandle());
  NSWindow* w = handle.window;
  if (!w) {
    if (attempt < 250) {
      __weak DewBrowser* weakSelf = self;
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        [weakSelf adoptForeignWindowAttempt:attempt + 1];
      });
    } else {
      [PendingForeignAdoptions() removeObject:self];
      Log("adoptForeignBrowser: no window after %d attempts", attempt);
      [self foreignWindowBecameKnown];
    }
    return;
  }
  [self adoptForeignWindow:w how:[NSString stringWithFormat:@"found after %d attempts", attempt]];
}

- (void)adoptForeignWindow:(NSWindow*)w how:(NSString*)how {
  [PendingForeignAdoptions() removeObject:self];
  // CEF says the same for every Chrome-created browser (IsPopup, GetOpenerIdentifier). Chrome's window tells: tabs and
  // normal windows are BrowserNativeWidgetWindow (immersive full screen), popups the plain widget. A new name in Chromium
  // reads as "not a popup": self-test chrometabs and E2E ui/mini-window catch it.
  _foreignWindowIsPopup = [NSStringFromClass(w.class) isEqualToString:@"NativeWidgetMacNSWindow"];
  Log("adoptForeignBrowser: window=%s %s: visible=%d alpha=%.2f key=%d", NSStringFromClass(w.class).UTF8String,
      how.UTF8String, w.isVisible, w.alphaValue, w.isKeyWindow);
  {
    NSView* wcv = FindSubviewOfClass(w.contentView, @"WebContentsViewCocoa", 0);
    if (wcv) {
      [self measureForeignInsets:w webContents:wcv];
    }
    if (wcv && !_ghostSizedByDew && _chromeWebContentsSize.width < 1 && wcv.bounds.size.width >= 1 &&
        wcv.bounds.size.height >= 1) {
      _chromeWebContentsSize = wcv.bounds.size;
    }
    if (!_ghostSizedByDew && _chromeContentSize.width < 1) {
      _chromeContentSize = [w contentRectForFrameRect:w.frame].size;
    }
    if (_foreignWindowIsPopup) {
      // The size Chrome laid the popup out at is the one the extension asked for (`chrome.windows.create` width / height,
      // less Chrome's title bar): the app's popup card takes it. Only Chrome's own layout counts: the web contents may
      // already be in Dew, the window sized to Dew's placeholder host view (800 × 600) by then (Chrome inserted them
      // right after showing the window and `tryReparent` ran before this). Their size as first seen in Chrome's window
      // tells exactly; else the window's content area as Chrome showed it, corrected once they're seen.
      if (_chromeWebContentsSize.width >= 1) {
        [self reportForeignPopupSize:_chromeWebContentsSize];
      } else if (_chromeContentSize.width >= 1) {
        [self reportForeignPopupSize:_chromeContentSize];
      }
    }
    if (_ghostNSWindow != w) {
      [self configureGhostNSWindow:w];
    }
    [self tryReparent];
    [self updateGhostVisibility];
  }
  [self foreignWindowBecameKnown];
}

// Where Chrome put the web contents in its window, while they are still there: the tab strip / toolbar / location bar
// above them (and anything around them) are kept out of the host view by these insets. Measured when the window is
// adopted, or by tryReparent just before it moves the web contents out if that comes first: the page can commit (or its
// renderer report ready) between Chrome showing the window and the adoption's next turn, and on a busy main thread
// that reparenting can win, leaving the insets at 0 and Chrome's UI in the page area for good (seen in 0.0.41).
- (void)measureForeignInsets:(NSWindow*)w webContents:(NSView*)wcv {
  NSRect content = [w.contentView convertRect:w.contentView.bounds toView:nil];
  NSRect web = [wcv convertRect:wcv.bounds toView:nil];
  _insets = NSEdgeInsetsMake(MAX(0, NSMaxY(content) - NSMaxY(web)), MAX(0, NSMinX(web) - NSMinX(content)),
                             MAX(0, NSMinY(web) - NSMinY(content)), MAX(0, NSMaxX(content) - NSMaxX(web)));
  if (!_foreignInsetsMeasured) {
    _firstInsets = _insets;
  }
  _maxInsetTop = MAX(_maxInsetTop, _insets.top);
  _foreignInsetsMeasured = YES;
  Log("adoptForeignBrowser: web contents insets t=%.0f l=%.0f b=%.0f r=%.0f", _insets.top, _insets.left, _insets.bottom,
      _insets.right);
}

// Chromium keeps laying out the adopted window: it places the reparented web contents where its layout puts them in
// the window's content view, which the container mirrors whenever the ghost's size is in step with it. So the web
// contents' frame there says how much of Chrome's UI is above and below them now (an infobar, a bookmarks bar, full
// screen hiding the toolbar, a first measurement taken too late): the top and bottom insets follow it and the ghost is
// resized, so only the web contents show in the host view. Not the sides: Chrome gives an extension's side panel the
// whole width it gets (measured: widening the ghost by the panel's width left the page 360 pt wide each time, the
// panel growing without end), so a side panel stays in the page area, as before.
- (void)followForeignLayout {
  if (!_foreignWindow || _closed || !_ghostNSWindow || !_webContentsView || _webContentsView.superview != _container ||
      _followingForeignLayout || ChromeUITrackingDisabled()) {
    return;
  }
  // Chromium lays the web contents out in the window's content view (its frame flipped against that height); the
  // container mirrors it up to the ghost's whole-point rounding (syncGeometry: NSIntegralRect, so a host view at
  // x = 250.5 makes the ghost 1 pt wider). More than that apart, a resize is under way: the ghost catches up at the end
  // of the pass, and Chromium lays out again.
  const NSSize cs = _container.bounds.size;
  const NSSize content = _ghostNSWindow.contentView.bounds.size;
  const NSSize host = _hostView.bounds.size;
  if (fabs(cs.width - content.width) > 1.5 || fabs(cs.height - content.height) > 1.5 || host.width < 1 || host.height < 1) {
    _foreignLayoutRecheck = YES;  // looked at again once the ghost is in step (end of syncGeometry)
    return;
  }
  const NSRect f = _webContentsView.frame;
  if (f.size.width < 1 || f.size.height < 1) {
    return;
  }
  NSEdgeInsets in = _insets;
  in.top = MAX(0, content.height - NSMaxY(f));
  in.bottom = MAX(0, NSMinY(f));
  // Up to 1.5 pt is the ghost's rounding against our own placement (a host-sized frame), not Chrome's UI.
  if (fabs(in.top - _insets.top) <= 1.5 && fabs(in.bottom - _insets.bottom) <= 1.5) {
    return;
  }
  // At most 10 changes a second (an infobar animates in ~8 layout steps): past that, one look again once the second is
  // over, so the insets settle on Chrome's last layout.
  const double now = NowMs();
  if (now - _foreignLayoutBurstStartMs > 1000) {
    _foreignLayoutBurstStartMs = now;
    _foreignLayoutBurst = 0;
    _foreignLayoutDeferred = NO;
  }
  if (++_foreignLayoutBurst > g_foreignLayoutBurstLimit) {
    if (!_foreignLayoutDeferred) {
      _foreignLayoutDeferred = YES;
      _foreignLayoutRateLimited++;
      __weak DewBrowser* weakSelf = self;
      const double wait = MAX(10.0, _foreignLayoutBurstStartMs + 1000 - now + 10);
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(wait * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
        [weakSelf followForeignLayout];
      });
    }
    return;
  }
  _foreignInsetUpdates++;
  if (_foreignInsetUpdates <= 5 || _foreignInsetUpdates % 50 == 0) {
    Log("browser %ld: Chrome's UI around the web contents changed: insets t=%.0f l=%.0f b=%.0f r=%.0f (were t=%.0f l=%.0f "
        "b=%.0f r=%.0f; update %ld)",
        (long)_handleIdentifier, in.top, in.left, in.bottom, in.right, _insets.top, _insets.left, _insets.bottom,
        _insets.right, (long)_foreignInsetUpdates);
  }
  if (!_foreignInsetsMeasured) {
    _firstInsets = in;
  }
  _insets = in;
  _maxInsetTop = MAX(_maxInsetTop, in.top);
  _foreignInsetsMeasured = YES;
  _followingForeignLayout = YES;  // our own frame changes below (and Chromium's layout inside them) are in step already
  _webContentsView.frame = NSMakeRect(in.left, in.bottom, host.width, host.height);
  [self syncContainerFrame];
  [self syncGeometry];
  _followingForeignLayout = NO;
  _foreignLayoutRecheck = YES;  // Chromium's layout for the new size, if it came inside the resize
  [self scheduleForeignLayoutRecheck];
}

- (void)scheduleForeignLayoutRecheck {
  if (!_foreignLayoutRecheck || !_foreignWindow || ChromeUITrackingDisabled()) {
    return;
  }
  _foreignLayoutRecheck = NO;
  __weak DewBrowser* weakSelf = self;
  dispatch_async(dispatch_get_main_queue(), ^{
    [weakSelf followForeignLayout];
  });
}

// Where an adopted window's web contents are on screen (what the host view shows): its content rect less the insets;
// empty when there is no Chrome UI above them (not adopted, nothing measured).
- (NSRect)webContentsRectInScreen {
  if (!_foreignWindow || _closed || !_ghostNSWindow || _insets.top < 1) {
    return NSZeroRect;
  }
  const NSRect c = [_ghostNSWindow contentRectForFrameRect:_ghostNSWindow.frame];
  return NSMakeRect(NSMinX(c) + _insets.left, NSMinY(c) + _insets.bottom, NSWidth(c) - _insets.left - _insets.right,
                    NSHeight(c) - _insets.top - _insets.bottom);
}

- (void)countChromeUIWindow:(NSString*)verdict {
  if (!_chromeUIWindows) {
    _chromeUIWindows = [NSMutableDictionary dictionary];
  }
  _chromeUIWindows[verdict] = @([_chromeUIWindows[verdict] integerValue] + 1);
}

- (void)popupChildReady:(DewBrowser*)child {
  if (_closed) {
    // The opener closed first, and its pending popups with it (-onBeforeClose): never handed to the app as a tab.
    [child close:YES];
    return;
  }
  for (auto it = _pendingPopups.begin(); it != _pendingPopups.end(); ++it) {
    if (it->second.child == child) {
      DewDisposition disposition = it->second.disposition;
      DewPopupFeatures* features = it->second.features;
      _pendingPopups.erase(it);
      [self.delegate browser:self didOpenChild:child disposition:disposition features:features];
      return;
    }
  }
  [self.delegate browser:self didOpenChild:child disposition:DewDispositionNewForegroundTab features:[DewPopupFeatures new]];
}

- (void)ghostWindowCreated:(CefRefPtr<CefWindow>)window {
  _ghostWindow = window;
  NSView* handle = CAST_CEF_WINDOW_HANDLE_TO_NSVIEW(window->GetWindowHandle());
  NSWindow* w = handle.window;
  if (!w) {
    Log("ghostWindowCreated: no NSWindow");
    return;
  }
  [self configureGhostNSWindow:w];
  NSColor* c = [_backgroundColor colorUsingColorSpace:NSColorSpace.sRGBColorSpace] ?: NSColor.whiteColor;
  cef_color_t bg = CefColorSetARGB(255, (int)(c.redComponent * 255), (int)(c.greenComponent * 255), (int)(c.blueComponent * 255));
  window->SetBackgroundColor(bg);
  if (_browserView) {
    _browserView->SetBackgroundColor(bg);
  }
  if (getenv("DEW_ENGINE_SHOW_GHOST")) {
    SetGhostOrderingAllowed(w, YES);
    window->Show();
    SetGhostOrderingAllowed(w, NO);
  }
  [self tryReparent];
}

- (void)configureGhostNSWindow:(NSWindow*)w {
  _ghostNSWindow = w;
  DewWeakBox* box = [DewWeakBox new];
  box.value = self;
  objc_setAssociatedObject(w, kGhostOwnerKey, box, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  objc_setAssociatedObject(w, kGhostMarkerKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  // Install on the widget base before any confirmation sheet can open. CefNSWindow's subclass hooks alone
  // cannot intercept its NativeWidgetMacNSWindow sheets (a foreign-tab adoption might never happen).
  if (Class widgetWindow = NSClassFromString(@"NativeWidgetMacNSWindow")) {
    InstallGhostWindowHooks(widgetWindow);
  }
  InstallGhostWindowHooks(w.class);
  if (w.isKeyWindow) {
    // Chromium activated the window before we could configure it (e.g. adopted Chrome-UI windows): hand key
    // status to the frontmost real window.
    NSWindow* target = NSApp.mainWindow;
    if (!target || IsGhost(target) || target == w) {
      target = nil;
      for (NSWindow* o in NSApp.orderedWindows) {
        if (o != w && o.isVisible && !IsGhost(o) && o.canBecomeKeyWindow) {
          target = o;
          break;
        }
      }
    }
    [target makeKeyWindow];
  }
  w.alphaValue = 0.0;
  w.ignoresMouseEvents = YES;
  w.hasShadow = NO;
  w.opaque = NO;
  w.backgroundColor = NSColor.clearColor;
  w.excludedFromWindowsMenu = YES;
  w.animationBehavior = NSWindowAnimationBehaviorNone;
  w.collectionBehavior = (w.collectionBehavior & ~(NSWindowCollectionBehaviorManaged)) |
                         NSWindowCollectionBehaviorTransient | NSWindowCollectionBehaviorIgnoresCycle |
                         NSWindowCollectionBehaviorFullScreenAuxiliary;
  w.hidesOnDeactivate = NO;
  // Never saved for window restoration (Dew restores its pages itself): each move of the page (every frame of a sidebar,
  // focus-mode or split-screen motion) had AppKit encode the ghost's state, two blocking WindowServer calls each time.
  w.restorable = NO;
  if (NSView* content = w.contentView) {
    InstallContentViewHooks(content.class);
  }
}

- (void)tryReparent {
  if (_closed || !_ghostNSWindow) {
    return;
  }
  NSView* content = _ghostNSWindow.contentView;
  if (!_compositorView || _compositorView.superview != _container) {
    NSView* comp = FindSubviewOfClass(content, @"ViewsCompositorSuperview", 0);
    if (comp) {
      _compositorView = comp;
    }
  }
  NSView* wcv = FindSubviewOfClass(content, @"WebContentsViewCocoa", 0);
  BOOL moved = NO;
  if (_compositorView && _compositorView.superview != _container) {
    [_compositorView removeFromSuperview];
    _compositorView.frame = _container.bounds;
    _compositorView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [_container addSubview:_compositorView positioned:NSWindowBelow relativeTo:nil];
    moved = YES;
  }
  if (wcv && wcv.superview != _container) {
    if (_foreignWindow && !_foreignInsetsMeasured && wcv.window == _ghostNSWindow && !ChromeUITrackingDisabled()) {
      [self measureForeignInsets:_ghostNSWindow webContents:wcv];
      [self syncContainerFrame];
    }
    if (_webContentsView && _webContentsView != wcv) {
      Log("browser %ld: WebContentsViewCocoa replaced", (long)_handleIdentifier);
    }
    if (_reparentedAtMs > 0) {
      _reattachCount++;
      Log("browser %ld: Chromium re-attached WebContentsViewCocoa to the ghost (count=%ld); moving back",
          (long)_handleIdentifier, (long)_reattachCount);
    }
    NSRect frame = wcv.frame;
    // Chrome's layout of a window it created, before Dew sizes it (whether it's a popup isn't always known yet).
    if (_foreignWindow && _reparentedAtMs == 0 && !_ghostSizedByDew && _chromeWebContentsSize.width < 1 &&
        frame.size.width >= 1 && frame.size.height >= 1) {
      _chromeWebContentsSize = frame.size;
      if (_foreignWindowIsPopup) {
        [self reportForeignPopupSize:frame.size];
      }
    }
    [wcv removeFromSuperview];
    NSSize cs = _container.bounds.size;
    wcv.frame = NSMakeRect(_insets.left, _insets.bottom, cs.width - _insets.left - _insets.right,
                           cs.height - _insets.top - _insets.bottom);
    (void)frame;
    [_container addSubview:wcv positioned:NSWindowAbove relativeTo:_compositorView];
    _webContentsView = wcv;
    moved = YES;
  }
  if (_compositorView.superview == _container && _webContentsView.superview == _container) {
    if (_reparentedAtMs == 0) {
      _reparentedAtMs = NowMs();
      Log("browser %ld reparented after %.1f ms", (long)_handleIdentifier, _reparentedAtMs - _createdAtMs);
    }
    if (moved) {
      [self instrumentRenderWidgetView];
      [self updateGhostVisibility];
      [self syncGeometry];
      if (_wantsFocus) {
        [self focusContent];
      }
    }
    return;
  }
  // Views not created yet: retry shortly.
  if (++_reparentAttempts < 400) {
    __weak DewBrowser* weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
      [weakSelf tryReparent];
    });
  } else {
    Log("browser %ld: giving up reparenting (comp=%p wcv=%p)", (long)_handleIdentifier, _compositorView, wcv);
  }
}

- (void)ghostContentChanged {
  if (_closed || !_ghostNSWindow) {
    return;
  }
  NSView* wcv = FindSubviewOfClass(_ghostNSWindow.contentView, @"WebContentsViewCocoa", 0);
  NSView* comp = FindSubviewOfClass(_ghostNSWindow.contentView, @"ViewsCompositorSuperview", 0);
  if (wcv || comp) {
    [self tryReparent];
  }
}

- (void)ghostWindowDestroyed {
  Log("browser %ld ghost destroyed", (long)_handleIdentifier);
  [self detachGhostFromParent];
  [_compositorView removeFromSuperview];
  _compositorView = nil;
  _ghostNSWindow = nil;
  _ghostWindow = nullptr;
}

- (void)ghostActivationRequested {
  // Chromium wants the page's window activated (window.focus(), PiP "back to tab", extension
  // tabs.update({active}), ...). Never activate the ghost; the app decides.
  if ([objc_getAssociatedObject(_ghostNSWindow, kGhostKeyAllowedKey) boolValue]) {
    return;
  }
  DewActivationReason reason = DewActivationReasonPageFocus;
  NSString* detail = @"window.focus";
  if (_isInPictureInPicture || _docPiP) {
    reason = DewActivationReasonPictureInPictureReturn;
    detail = @"picture-in-picture";
  }
  Log("browser %ld requested activation (%s)", (long)_handleIdentifier, detail.UTF8String);
  __weak DewBrowser* weakSelf = self;
  dispatch_async(dispatch_get_main_queue(), ^{
    DewBrowser* s = weakSelf;
    if (s && !s->_closed) {
      [s.delegate browser:s requestsActivation:reason detail:detail];
    }
  });
}

// MARK: Geometry & visibility

- (void)pollHostVisible:(int)attempt {
  __weak DewBrowser* weakSelf = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 16 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
    DewBrowser* s = weakSelf;
    if (!s || s->_closed) {
      return;
    }
    NSWindow* host = s->_hostView.window;
    if (host.isVisible || !host || attempt > 190) {
      s->_awaitingHostVisible = NO;
      [s updateGhostVisibility];
      return;
    }
    [s pollHostVisible:attempt + 1];
  });
}

// The host window must be on screen: a ghost attached (addChildWindow:) to a window that has never been ordered in
// is ordered in by AppKit without Chromium seeing a visibility change, and its widget stays "hidden" — no frames,
// no resizes (E2E / UI embed views before showing the window). Host occlusion changes re-run this.
- (BOOL)shouldShowGhost {
  return !_closed && _active && _ghostNSWindow && _hostView.window && _hostView.window.isVisible &&
         !_hostView.isHiddenOrHasHiddenAncestor && _compositorView.superview == _container;
}

- (void)detachGhostFromParent {
  if (_parentWindow && _ghostNSWindow) {
    [_parentWindow removeChildWindow:_ghostNSWindow];
  }
  _parentWindow = nil;
  if (_ghostNSWindow && _ghostNSWindow.isVisible) {
    [_ghostNSWindow orderOut:nil];
  }
  _ghostVisible = NO;
}

- (void)updateGhostVisibility {
  BOOL show = [self shouldShowGhost];
  NSWindow* host = _hostView.window;
  if (!show && host && !host.isVisible && _active && !_closed && !_awaitingHostVisible) {
    // Embedded before its window is shown: AppKit doesn't always post an occlusion change we can rely on right
    // away, so also re-check shortly (≤ 3 s).
    _awaitingHostVisible = YES;
    [self pollHostVisible:0];
  }
  if (show) {
    [self syncGeometry];
    if (_parentWindow != host) {
      if (_parentWindow) {
        [_parentWindow removeChildWindow:_ghostNSWindow];
      }
      SetGhostOrderingAllowed(_ghostNSWindow, YES);
      if (host.isVisible) {
        [_ghostNSWindow orderWindow:NSWindowAbove relativeTo:host.windowNumber];
      }
      [host addChildWindow:_ghostNSWindow ordered:NSWindowAbove];
      SetGhostOrderingAllowed(_ghostNSWindow, NO);
      _parentWindow = host;
      id d = _ghostNSWindow.delegate;
      if ([d respondsToSelector:NSSelectorFromString(@"onWindowOrderChanged:")]) {
        ((void (*)(id, SEL, id))objc_msgSend)(d, NSSelectorFromString(@"onWindowOrderChanged:"), nil);
      }
    }
    _ghostVisible = YES;
  } else if (_ghostVisible || _parentWindow) {
    [self scheduleGhostDetach];
  }
}

// A page leaving the screen (another page shown, ⌘T's fresh New Page, a page into a mini-window): its ghost window is
// ordered out once the frame's commit is done, as `syncGeometry` waits for it: inside the commit, `orderOut:` blocked
// the frame on WindowServer (8 ms of ⌘T's first frame). The ghost is invisible and ignores
// the mouse, so the turn it stays changes nothing; if the page came back meanwhile, it stays.
- (void)scheduleGhostDetach {
  if (_ghostDetachScheduled) {
    return;
  }
  _ghostDetachScheduled = YES;
  __weak DewBrowser* weakSelf = self;
  CFRunLoopObserverRef observer = CFRunLoopObserverCreateWithHandler(
      kCFAllocatorDefault, kCFRunLoopBeforeWaiting | kCFRunLoopExit, false, 2000001, ^(CFRunLoopObserverRef, CFRunLoopActivity) {
        DewBrowser* s = weakSelf;
        if (s && s->_ghostDetachScheduled) {
          s->_ghostDetachScheduled = NO;
          if (![s shouldShowGhost] && (s->_ghostVisible || s->_parentWindow)) {
            [s detachGhostFromParent];
          }
        }
      });
  CFRunLoopAddObserver(CFRunLoopGetMain(), observer, kCFRunLoopCommonModes);
  CFRelease(observer);
  CFRunLoopWakeUp(CFRunLoopGetMain());
}

+ (void)setGhostMovesHeld:(BOOL)held forWindow:(NSWindow*)window {
  DewPumpNoteActivity();  // a shell motion starts or ends: the message pump keeps its busy bound for 2 s (DewPumpBound.h)
  NSHashTable<NSWindow*>* windows = GhostMovesHeldWindows();
  if (held) {
    [windows addObject:window];
    return;
  }
  if (![windows containsObject:window]) {
    return;
  }
  [windows removeObject:window];
  for (DewBrowser* browser in LiveBrowsers().allObjects) {
    if (browser->_hostView.window != window) {
      continue;
    }
    if (browser->_ghostMoveHeld) {
      [browser syncGeometry];
    }
    if (browser->_topSampleWanted) {
      [browser pumpTopSample];  // a top-colour capture held through the slide
    }
  }
}

- (void)syncGeometry {
  if (!_ghostNSWindow || _closed) {
    return;
  }
  NSWindow* host = _hostView.window;
  NSSize size = _hostView.bounds.size;
  if (size.width < 1 || size.height < 1) {
    return;
  }
  NSRect frameInScreen;
  if (host) {
    NSRect inWindow = [_hostView convertRect:_hostView.bounds toView:nil];
    frameInScreen = [host convertRectToScreen:inWindow];
  } else {
    frameInScreen = NSMakeRect(_lastGhostFrame.origin.x, _lastGhostFrame.origin.y, size.width, size.height);
  }
  frameInScreen = NSIntegralRect(frameInScreen);
  // Never ask Chromium for a surface larger than the GPU's max texture size (16384 px): an oversized ghost made
  // the shared image allocation fail and the GPU context was lost for every browser (nothing painted anymore).
  const CGFloat scale = MAX(1.0, host.backingScaleFactor ?: _ghostNSWindow.backingScaleFactor);
  const CGFloat maxPoints = floor(16384.0 / scale) - 2 * MAX(_insets.left + _insets.right, _insets.top + _insets.bottom);
  if (frameInScreen.size.width > maxPoints || frameInScreen.size.height > maxPoints) {
    frameInScreen.size.width = MIN(frameInScreen.size.width, maxPoints);
    frameInScreen.size.height = MIN(frameInScreen.size.height, maxPoints);
    if (!_loggedOversize) {
      _loggedOversize = YES;
      Log("browser %ld: host view %.0fx%.0f exceeds the max surface size; clamped", (long)_handleIdentifier,
          size.width, size.height);
    }
  }
  // Chrome-UI windows keep their tab strip / toolbar above the web contents: extend the ghost (and the
  // compositor container, clipped by hostView) so the web contents land exactly on hostView.
  frameInScreen = NSMakeRect(frameInScreen.origin.x - _insets.left, frameInScreen.origin.y - _insets.bottom,
                             frameInScreen.size.width + _insets.left + _insets.right,
                             frameInScreen.size.height + _insets.top + _insets.bottom);
  NSRect containerFrame = NSMakeRect(-_insets.left, -_insets.bottom, size.width + _insets.left + _insets.right,
                                     size.height + _insets.top + _insets.bottom);
  if (!NSEqualRects(_container.frame, containerFrame)) {
    _container.frame = containerFrame;
  }
  if (NSEqualRects(frameInScreen, _lastGhostFrame) && NSEqualRects(_ghostNSWindow.frame, frameInScreen)) {
    [self scheduleContentFill];
    [self scheduleForeignLayoutRecheck];
    return;
  }
  // The window's shell is sliding and only the position changed: the ghost stays until the slide ends. Input methods
  // still get fresh coordinates (their caret rect comes from the view, not the ghost). Not while VoiceOver or Switch
  // Control runs: the page's bounds macOS accessibility reads follow the ghost (below), and they read them mid-slide.
  if (host && [GhostMovesHeldWindows() containsObject:host] && NSEqualSizes(frameInScreen.size, _lastGhostFrame.size) &&
      NSEqualRects(_ghostNSWindow.frame, [_ghostNSWindow frameRectForContentRect:_lastGhostFrame]) &&
      !NSWorkspace.sharedWorkspace.voiceOverEnabled && !NSWorkspace.sharedWorkspace.switchControlEnabled) {
    _ghostMoveHeld = YES;
    [[self renderWidgetView].inputContext invalidateCharacterCoordinates];
    [self scheduleContentFill];
    return;
  }
  _ghostMoveHeld = NO;
  _lastGhostFrame = frameInScreen;
  NSRect windowFrame = [_ghostNSWindow frameRectForContentRect:frameInScreen];
  _settingGhostFrame = YES;
  _ghostSizedByDew = YES;
  [_ghostNSWindow setFrame:windowFrame display:NO];
  _settingGhostFrame = NO;
  [self enforceContentFill];
  // Moving an ancestor (sidebar / split-pane layout) leaves the render widget's own frame unchanged. Chromium
  // does not observe ancestor layout, so its cached GetViewBounds() — used by macOS accessibility — otherwise keeps
  // the old screen position even though firstRectForCharacterRange is correct. (The SMS code bubble is placed from
  // the view's frame instead: DewEngineCore's InstallOneTimeCodeAnchorFix.)
  NSView* rwhv = [self renderWidgetView];
  for (NSString* name in @[ @"sendWindowFrameInScreenToHost", @"sendViewBoundsInWindowToHost" ]) {
    SEL selector = NSSelectorFromString(name);
    if ([rwhv respondsToSelector:selector]) {
      ((void (*)(id, SEL))objc_msgSend)(rwhv, selector);
    }
  }
  [rwhv.inputContext invalidateCharacterCoordinates];
  [self scheduleContentFill];
  [self scheduleForeignLayoutRecheck];
}

// The host view's frame, its superview's and every ancestor's each notify here (origin and size apart): an animation
// frame or a split divider step sent several per run-loop pass, each moving the ghost window and messaging the renderer.
// All of it is synced once per pass, after Core Animation's commit and before the next event is handled (input and IME
// coordinates stay current); the compositor container too, unless it follows the host at once (not
// `containerHeldFromLayout`, or the kill switch DEW_PAGE_RESIZE_IN_LAYOUT=1).
- (void)hostViewGeometryChanged {
  if (![self containerHeldFromLayout]) {
    [self syncContainerFrame];
  }
  [self scheduleGeometrySync];
  [self topEdgeGeometryChanged];
}

// The container follows the host after the pass's commit (`-[DewHostView resizeSubviewsWithOldSize:]`): a page shown in a
// window, whose geometry sync sizes it (it has a ghost), and not one Chromium sizes or lays out itself (auto-resizing
// extension popups, Chrome-created windows). Out of a window, or before the ghost exists, it follows at once, as before.
- (NSView*)containerHeldFromLayout {
  if (kPageResizeInLayout || _closed || !_ghostNSWindow || !_hostView.window || _autoResize || _foreignWindow) {
    return nil;
  }
  return _container;
}

- (void)syncContainerFrame {
  NSSize size = _hostView.bounds.size;
  if (!_ghostNSWindow || _closed || size.width < 1 || size.height < 1) {
    return;
  }
  NSRect containerFrame = NSMakeRect(-_insets.left, -_insets.bottom, size.width + _insets.left + _insets.right,
                                     size.height + _insets.top + _insets.bottom);
  if (!NSEqualRects(_container.frame, containerFrame)) {
    _container.frame = containerFrame;
  }
}

- (void)scheduleGeometrySync {
  if (_geometrySyncScheduled) {
    return;
  }
  _geometrySyncScheduled = YES;
  __weak DewBrowser* weakSelf = self;
  // Order 2,000,001: after the commit observer (2,000,000) of the same pass; `exit`: before an event is dispatched.
  CFRunLoopObserverRef observer = CFRunLoopObserverCreateWithHandler(
      kCFAllocatorDefault, kCFRunLoopBeforeWaiting | kCFRunLoopExit, false, 2000001, ^(CFRunLoopObserverRef, CFRunLoopActivity) {
        DewBrowser* s = weakSelf;
        if (s && s->_geometrySyncScheduled) {
          s->_geometrySyncScheduled = NO;
          [s syncGeometry];
        }
      });
  CFRunLoopAddObserver(CFRunLoopGetMain(), observer, kCFRunLoopCommonModes);
  CFRelease(observer);
  // Asked during that commit (layout): the next pass comes at once.
  CFRunLoopWakeUp(CFRunLoopGetMain());
}

- (void)topEdgeGeometryChanged {
  const CGFloat width = _hostView.bounds.size.width;
  if (fabs(width - _lastHostWidth) < 0.5) {
    return;
  }
  _lastHostWidth = width;
  [self topEdgeLayoutChanged];
}

// The page's top can look different at another layout width (split screen, window or sidebar resize, zoom; a gradient
// laid out in pixels, a responsive header): measure it once more after the change has settled. Nothing is captured
// while it keeps changing (`scheduleTopColorSample:` defers captures until it settles).
- (void)topEdgeLayoutChanged {
  _lastWidthChangeTime = DewUptime();
  ++_activityGeneration;
  _topSampleGeometryRetries = 0;
  _topChurnInterval = 1.0;  // the edge shown was measured at the old width: no backoff before the new one
  if (!_topEdgeSampled) {
    return;  // the document's own samples are still to come
  }
  const NSUInteger settle = ++_topEdgeSettleCount;
  __weak DewBrowser* weakSelf = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kTopSampleWidthSettle * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    DewBrowser* s = weakSelf;
    if (s && s->_topEdgeSettleCount == settle &&
        (fabs(s->_hostView.bounds.size.width - s->_topEdgeWidth) >= 0.5 || fabs(s->_zoomLevel - s->_topEdgeZoom) > 0.0001)) {
      [s scheduleTopColorSample:0];
    }
  });
}

// Chromium's occlusion checker keeps an "occluded" flag per window and ignores occlusion changes of windows that hold no
// page. A page moved into a window that was uncovered while it held none (the main window while its page was in a
// mini-window) reads the stale flag and stays occluded: no frames, no scrolling (seen 2026-10-29 with a page picked in
// ⌥⌘N's bar over another app, then brought back). The checker recomputes every window's flag on the next turn.
static void ScheduleChromiumOcclusionUpdate() {
  Class checker = NSClassFromString(@"WebContentsOcclusionCheckerMac");
  SEL shared = NSSelectorFromString(@"sharedInstance");
  SEL schedule = NSSelectorFromString(@"scheduleOcclusionStateUpdates");
  if (![checker respondsToSelector:shared]) {
    return;
  }
  id instance = ((id (*)(id, SEL))objc_msgSend)(checker, shared);
  if ([instance respondsToSelector:schedule]) {
    ((void (*)(id, SEL))objc_msgSend)(instance, schedule);
  }
}

// Whether a window in front of `window` in WindowServer's order now covers its frame, by the checker's own test of what
// can cover (`-windowCanOccludeOtherWindows:`). Unknown (no such test, `window` not listed): YES, the checker's answer.
static BOOL CoveredInWindowServerOrder(id checker, NSWindow* window) {
  SEL canOcclude = NSSelectorFromString(@"windowCanOccludeOtherWindows:");
  NSArray<NSNumber*>* numbers = [NSWindow windowNumbersWithOptions:0];  // this app's, front to back
  if (![checker respondsToSelector:canOcclude] || ![numbers containsObject:@(window.windowNumber)]) {
    return YES;
  }
  for (NSNumber* number in numbers) {
    if (number.integerValue == window.windowNumber) {
      return NO;
    }
    NSWindow* front = [NSApp windowWithWindowNumber:number.integerValue];
    if (front.isVisible && ((BOOL (*)(id, SEL, id))objc_msgSend)(checker, canOcclude, front) &&
        NSContainsRect(front.frame, window.frame)) {
      return YES;
    }
  }
  return YES;
}

// Chromium's occlusion checker (its own test of what covers a window, beside macOS's) counts a window as covered when
// the key or main window at its level contains its frame, even listed behind it: it takes the window list for stale
// then (a window made active before WindowServer reorders, ⌘`). A mini-window in front of the main window, which stays
// key and main, would be "covered": its pages marked occluded, and a pop-up shown there again (after its own question)
// hidden, so the first click on its page would only make the window key. A window macOS says is on screen is covered
// only when one in front of it in WindowServer's order now covers it. Only a "covered" answer is asked again: one the
// checker gives as not covered, or with the displays asleep, stands.
static void InstallOcclusionCheckerHook(void) {
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    Class cls = NSClassFromString(@"WebContentsOcclusionCheckerMac");
    SEL sel = NSSelectorFromString(@"isWindowOccluded:windowList:");
    Ivar asleep = cls ? class_getInstanceVariable(cls, "_displaysAreAsleep") : nullptr;
    if (!cls || !class_getInstanceMethod(cls, sel) || !asleep) {
      // A selector or ivar renamed in an engine update shows here: mini-windows over the main window read as covered again.
      Log("occlusion checker hook: not installed (WebContentsOcclusionCheckerMac changed)");
      return;
    }
    const ptrdiff_t asleepOffset = ivar_getOffset(asleep);
    Hook(cls, sel, ^id(IMP orig) {
      return ^BOOL(id self, NSWindow* window, NSArray* list) {
        const BOOL occluded = ((BOOL (*)(id, SEL, id, id))orig)(self, sel, window, list);
        const BOOL displaysAsleep = *(BOOL*)((uint8_t*)(__bridge void*)self + asleepOffset);
        if (!occluded || displaysAsleep || !(window.occlusionState & NSWindowOcclusionStateVisible)) {
          return occluded;
        }
        const BOOL covered = CoveredInWindowServerOrder(self, window);
        static NSUInteger uncovered = 0;
        if (!covered && (++uncovered <= 3 || uncovered % 50 == 0)) {
          Log("occlusion checker: a window in front was counted as covered; not covered in WindowServer's order "
              "(%lu so far)", (unsigned long)uncovered);
        }
        return covered;
      };
    });
  });
}

// `ScheduleChromiumOcclusionUpdate` once this pass's commit is done, once however many pages asked: the checker asks
// WindowServer for the window list (twice, 10 + 7 ms) and ran inside the frame of a page coming back (Esc out of ⌘T, any
// page switch).
static void ScheduleChromiumOcclusionUpdateAfterCommit() {
  static BOOL scheduled = NO;
  if (scheduled) {
    return;
  }
  scheduled = YES;
  CFRunLoopObserverRef observer = CFRunLoopObserverCreateWithHandler(
      kCFAllocatorDefault, kCFRunLoopBeforeWaiting | kCFRunLoopExit, false, 2000002, ^(CFRunLoopObserverRef, CFRunLoopActivity) {
        if (scheduled) {
          scheduled = NO;
          ScheduleChromiumOcclusionUpdate();
        }
      });
  CFRunLoopAddObserver(CFRunLoopGetMain(), observer, kCFRunLoopCommonModes);
  CFRelease(observer);
  CFRunLoopWakeUp(CFRunLoopGetMain());
}

- (void)hostViewWindowChanged {
  [self updateGhostVisibility];
  [self syncGeometry];
  [self observeFirstResponder];
  if (_hostView.window) {
    InstallOcclusionCheckerHook();
    ScheduleChromiumOcclusionUpdateAfterCommit();
  }
  if (_wantsFocus && _hostView.window) {
    [self focusContent];
  }
  if (_topSampleWanted && _hostView.window && [self shouldShowGhost]) {
    [self pumpTopSample];  // a capture held through the old window's slide; held again if this window is sliding
  }
}

- (void)hostViewVisibilityChanged {
  [self updateGhostVisibility];
}

- (void)setVisible:(BOOL)visible {
  if (_active == visible) {
    return;
  }
  _active = visible;
  [self sendShownStateToFrame:nullptr];
  if (!visible && !kKeySearchOnHide) {
    // Hiding the view that has the keyboard focus makes AppKit look for the next key view over the whole window, its
    // sidebar rows included: about 28 ms of a switch on a real profile. Here the page's views have no
    // next key view while they hide, so AppKit gives the focus to the window at once. The order stays AppKit's own:
    // the page is hidden before it loses the focus, so it never draws itself unfocused on screen (taking the focus
    // first did: a focus ring or caret gone one frame before the switch). The page shown next gets the focus 50 ms
    // later as always (AppState.focusDisplayedPage).
    NSWindow* w = _hostView.window;
    auto inside = [&] {
      NSResponder* fr = w.firstResponder;
      return [fr isKindOfClass:NSView.class] && [(NSView*)fr isDescendantOf:_container];
    };
    if (w && inside()) {
      if (NSView* rwhv = [self renderWidgetView]) {
        InstallRWHVHooks(rwhv.class);
      }
      NSUInteger skippedBefore = g_keySearchesSkipped;
      NSView* container = _container;
      [HidingFocusedContainers() addObject:container];
      @try {
        _container.hidden = YES;
      } @finally {
        [HidingFocusedContainers() removeObjectIdenticalTo:container];  // never left behind: Tab out would stop working
      }
      BOOL askedAppKit = g_keySearchesSkipped > skippedBefore;  // AppKit asked for the next key view and got none
      BOOL windowTookIt = w.firstResponder == w;  // AppKit's own hand-over, before any of Dew's
      if (windowTookIt) {
        ++_focusReleasedOnHide;  // no view was picked for it, so no search ran
        static NSUInteger handOvers = 0;
        if (++handOvers <= 3 || handOvers % 50 == 0) {
          Log("browser %ld: hidden with the focus: the window took it, no key-view search (%lu so far%s)",
              (long)_handleIdentifier, (unsigned long)handOvers, askedAppKit ? "" : "; AppKit didn't ask");
        }
      } else if (inside()) {
        [w makeFirstResponder:nil];  // AppKit left it there: hidden by now, so the blur paints nothing
        ++_focusReleasedAfterHide;
        static NSUInteger moves = 0;
        if (++moves <= 3 || moves % 50 == 0) {
          Log("browser %ld: hidden with the focus: AppKit left it inside; Dew gave it to the window after the hide "
              "(%lu so far)", (long)_handleIdentifier, (unsigned long)moves);
        }
      }
    }
  }
  _container.hidden = !visible;
  if (!visible) {
    _wantsFocus = NO;
    _evictReloadAsked = NO;  // an evicted page's reload is asked again when it shows next
    ++_pingDeadline;  // a hidden page isn't reported; its question stays out (the answer still means it recovered)
  }
  [self updateGhostVisibility];
  if (visible && !_discarded && [self discardedElsewhere]) {
    Log("browser %ld: shown discarded by Chromium; loading it again", (long)_handleIdentifier);
    [self markDiscarded];
  }
  if (visible && _discarded) {
    [self reloadIfDiscarded];
  }
  if (visible && _pingID) {
    [self armPingDeadline];  // shown again, still unanswered: watched again (the app keeps its count of asks)
  }
  if (visible) {
    [self askMainRendererPIDIfUnknown];
  }
  if (visible) {
    // Shown again: measured once it has painted, unless the accepted measurement still stands (or one is due anyway).
    if (_topSampleWanted || ![self acceptedMeasurementStands]) {
      [self requestTopSample:0.35];
    } else {
      ++_topSampleReuses;
    }
  }
}

// The renderer helper holds a hidden page's window.print() until Dew shows the page (kPrintHold).
- (void)sendShownStateToFrame:(CefRefPtr<CefFrame>)frame {
  if (!_cefBrowser || _closed) {
    return;
  }
  auto send = [&](CefRefPtr<CefFrame> f) {
    if (!f || !f->IsValid()) {
      return;
    }
    CefRefPtr<CefProcessMessage> msg = CefProcessMessage::Create(DEW_MSG_SHOWN);
    msg->GetArgumentList()->SetBool(0, _active);
    f->SendProcessMessage(PID_RENDERER, msg);
  };
  if (frame) {
    send(frame);
    return;
  }
  std::vector<CefString> ids;
  _cefBrowser->GetFrameIdentifiers(ids);
  for (const auto& fid : ids) {
    send(_cefBrowser->GetFrameByIdentifier(fid));
  }
}

- (void)activate {
  if (_closed) {
    return;  // the engine let go of it (-browserUnregistered:): never its profile's current page again
  }
  [_engine browserActivated:self];
  _current = YES;
  [self makeChromeLastActive];
}

- (void)resignCurrent {
  _current = NO;
}

// Chrome derives the extension "current / lastFocused window" from the browser activation order, which
// BrowserView updates when its widget's key status changes (paint-as-active). Instead of making the ghost key
// (a real AppKit key change: flicker, blur/focus events, and a stuck key ghost if nothing re-keys the host),
// deliver the key-status change straight to the ghost's ViewsNSWindowDelegate: Chromium sees the widget
// activate and deactivate, AppKit never changes the key window.
- (void)makeChromeLastActive {
  if (getenv("DEW_ENGINE_NO_ACTIVATE")) {
    return;
  }
  NSWindow* ghost = _ghostNSWindow;
  if (!ghost || _closed) {
    return;
  }
  id delegate = ghost.delegate;
  if (![delegate respondsToSelector:@selector(windowDidBecomeKey:)] ||
      ![delegate respondsToSelector:@selector(windowDidResignKey:)]) {
    return;
  }
  NSWindow* host = _hostView.window;
  NSResponder* hostResponder = host.firstResponder;
  [delegate windowDidBecomeKey:[NSNotification notificationWithName:NSWindowDidBecomeKeyNotification object:ghost]];
  [delegate windowDidResignKey:[NSNotification notificationWithName:NSWindowDidResignKeyNotification object:ghost]];
  // Chrome may restore focus to the page on first activation; Dew decides about focus (focusContent).
  if (host && hostResponder && host.firstResponder != hostResponder && !_wantsFocus) {
    [host makeFirstResponder:hostResponder];
  }
}

- (void)setIgnoresMouseMoves:(BOOL)ignore {
  const BOOL changed = _ignoresMouseMoves != ignore;
  _ignoresMouseMoves = ignore;
  [self instrumentRenderWidgetView];
  if (!changed) {
    return;
  }
  // The page's cursor rect goes while it's covered and comes back after (the `resetCursorRects` hook); its own pointer
  // follows on the next move over it.
  NSView* rwhv = [self renderWidgetView];
  NSWindow* w = rwhv.window;
  if (!w) {
    return;
  }
  [w invalidateCursorRectsForView:rwhv];
  // Covered under a still pointer: the page's pointer (one it hid too) gives way to the arrow at once, not on the next
  // move; what covers it sets its own from there.
  if (ignore && w.isKeyWindow) {
    const NSPoint p = [rwhv convertPoint:[w convertPointFromScreen:NSEvent.mouseLocation] fromView:nil];
    if (NSPointInRect(p, rwhv.visibleRect)) {
      [NSCursor.arrowCursor set];
    }
  }
}

// Root cause of "the host resized but the page kept its old size" (E2E render, mini-window move):
// after the reparented WebContentsViewCocoa is resized, its RenderWidgetHostViewCocoa can keep the previous size
// (measured: wcv 1100x760, RWHV {{0,58},{1184,702}}) — Chromium sizes the RWHV from its own model of the contents
// bounds, which can be applied before/after our geometry change in either order. The page size follows the RWHV,
// so it stayed stale until the next resize. We own the reparented wcv: its RWHV always fills it (except for
// auto-resizing extension popups, whose size Chromium picks). Checked after every geometry change and whenever
// either view's frame changes (coalesced to the next run-loop turn).
- (void)enforceContentFill {
  if (_closed || _autoResize || !_webContentsView) {
    return;
  }
  NSRect bounds = _webContentsView.bounds;
  for (NSView* sub in _webContentsView.subviews) {
    if ([NSStringFromClass(sub.class) isEqualToString:@"RenderWidgetHostViewCocoa"] && !NSEqualRects(sub.frame, bounds)) {
      _fillCorrections++;
      if (_fillCorrections <= 3 || _fillCorrections % 50 == 0) {
        Log("browser %ld: RWHV %s != web contents %s; resizing (correction %ld)", (long)_handleIdentifier,
            NSStringFromRect(sub.frame).UTF8String, NSStringFromRect(bounds).UTF8String, (long)_fillCorrections);
      }
      sub.frame = bounds;
    }
  }
}

- (void)scheduleContentFill {
  if (_fillScheduled) {
    return;
  }
  _fillScheduled = YES;
  __weak DewBrowser* weakSelf = self;
  CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, ^{
    DewBrowser* s = weakSelf;
    if (s) {
      s->_fillScheduled = NO;
      [s enforceContentFill];
    }
  });
  CFRunLoopWakeUp(CFRunLoopGetMain());
}

- (void)observeContentFrames {
  NSNotificationCenter* nc = NSNotificationCenter.defaultCenter;
  for (id o in _fillObservers) {
    [nc removeObserver:o];
  }
  _fillObservers = [NSMutableArray array];
  __weak DewBrowser* weakSelf = self;
  NSMutableArray* views = [NSMutableArray array];
  if (_webContentsView) {
    [views addObject:_webContentsView];
  }
  if (NSView* rwhv = [self renderWidgetView]) {
    [views addObject:rwhv];
  }
  for (NSView* v in views) {
    v.postsFrameChangedNotifications = YES;
    [_fillObservers addObject:[nc addObserverForName:NSViewFrameDidChangeNotification
                                              object:v
                                               queue:nil
                                          usingBlock:^(NSNotification* n) {
                                            DewBrowser* s = weakSelf;
                                            [s scheduleContentFill];
                                            if (s && n.object == s->_webContentsView) {
                                              [s followForeignLayout];
                                            }
                                          }]];
  }
}

- (void)instrumentRenderWidgetView {
  [self observeContentFrames];
  [self scheduleContentFill];
  NSView* rwhv = [self renderWidgetView];
  if (!rwhv) {
    return;
  }
  if (!objc_getAssociatedObject(rwhv, kRWHVOwnerKey)) {
    DewWeakBox* box = [DewWeakBox new];
    box.value = self;
    objc_setAssociatedObject(rwhv, kRWHVOwnerKey, box, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    InstallRWHVHooks(rwhv.class);
  }
}

// MARK: Focus

- (NSView*)renderWidgetView {
  return FindSubviewOfClass(_webContentsView, @"RenderWidgetHostViewCocoa", 0);
}

- (void)focusContent {
  NSWindow* w = _hostView.window;
  NSView* rwhv = [self renderWidgetView];
  if (!w || !rwhv || !_active) {
    _wantsFocus = YES;
    return;
  }
  _wantsFocus = NO;
  if (w.firstResponder != rwhv) {
    [w makeFirstResponder:rwhv];
  }
}

static const void* kFirstResponderContext = &kFirstResponderContext;

- (void)observeFirstResponder {
  static NSMapTable* observed = [NSMapTable weakToWeakObjectsMapTable];
  // A closed browser observes nothing, wherever its host view goes: the window would keep (unretained) a browser the
  // app lets go.
  NSWindow* target = _closed ? nil : _hostView.window;
  NSWindow* old = [observed objectForKey:self];
  if (old == target && (target || !_hostOcclusionObserver)) {
    return;
  }
  if (old) {
    @try {
      [old removeObserver:self forKeyPath:@"firstResponder" context:(void*)kFirstResponderContext];
    } @catch (NSException*) {
    }
    [observed removeObjectForKey:self];
  }
  if (target) {
    [target addObserver:self forKeyPath:@"firstResponder" options:0 context:(void*)kFirstResponderContext];
    [observed setObject:target forKey:self];
  }
  // Host window ordered in / out, minimised, restored: occlusion changes with each (see -shouldShowGhost).
  for (id o in (NSArray*)_hostOcclusionObserver) {
    [NSNotificationCenter.defaultCenter removeObserver:o];
  }
  _hostOcclusionObserver = nil;
  if (NSWindow* w = target) {
    __weak DewBrowser* weakSelf = self;
    NSMutableArray* observers = [NSMutableArray array];
    for (NSNotificationName name in @[ NSWindowDidChangeOcclusionStateNotification, NSWindowDidBecomeKeyNotification,
                                       NSWindowDidBecomeMainNotification, NSWindowDidDeminiaturizeNotification ]) {
      [observers addObject:[NSNotificationCenter.defaultCenter addObserverForName:name
                                                                           object:w
                                                                            queue:nil
                                                                       usingBlock:^(NSNotification*) {
                                                                         [weakSelf updateGhostVisibility];
                                                                       }]];
    }
    _hostOcclusionObserver = observers;
  }
}

- (void)observeValueForKeyPath:(NSString*)keyPath ofObject:(id)object change:(NSDictionary*)change context:(void*)context {
  if (context != kFirstResponderContext) {
    [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
    return;
  }
  NSResponder* fr = [(NSWindow*)object firstResponder];
  BOOL focused = [fr isKindOfClass:NSView.class] && [(NSView*)fr isDescendantOf:_hostView];
  if (focused != _hasFocus) {
    _hasFocus = focused;
    [self.delegate browser:self didChangeFocus:focused];
  }
}

- (void)onGotFocus {
}

- (void)onTakeFocus:(BOOL)next {
  NSWindow* w = _hostView.window;
  if (w && [w.firstResponder isKindOfClass:NSView.class] && [(NSView*)w.firstResponder isDescendantOf:_hostView]) {
    if (next) {
      [w selectKeyViewFollowingView:_hostView];
    } else {
      [w selectKeyViewPrecedingView:_hostView];
    }
  }
}

- (BOOL)onSetFocusFromSource:(int)source {
  // Pages (navigation/system focus) must not steal focus from Dew UI: only allow when the page already
  // has keyboard focus or the app asked for it.
  if (source == FOCUS_SOURCE_NAVIGATION || source == FOCUS_SOURCE_SYSTEM) {
    return !(_hasFocus || _wantsFocus);
  }
  return NO;
}

// MARK: Lifecycle callbacks

- (void)onAfterCreated:(CefRefPtr<CefBrowser>)browser {
  if (_cefBrowser) {
    return;
  }
  _cefBrowser = browser;
  Log("browser %ld created as cef %d in %.1f ms", (long)_handleIdentifier, browser->GetIdentifier(), NowMs() - _createdAtMs);
  [self registerDevToolsObserver];
  [_engine browserCreated:self];
  [self runAfterCreate];
  if (_pendingClose) {
    [self close:_pendingCloseForce];
    return;
  }
  // A popup / new tab opened by a Chrome-created tab (its opener lives in a Chrome window, not a CefBrowserView): CEF
  // never calls OnPopupBrowserViewCreated for it and shows it in Chrome's default window instead (a visible raw Chrome
  // window, no sub-page). Adopt that window like a Chrome-created tab and hand the child to the opener's delegate like
  // any other popup.
  DewBrowser* opener = self.opener;
  if (opener && !_browserView && !_ghostWindow && ![opener isViewsHosted]) {
    Log("browser %ld: popup of Chrome-created browser %ld → adopting its Chrome window", (long)_handleIdentifier,
        (long)opener.handleIdentifier);
    NSMutableSet* existing = [NSMutableSet set];
    for (NSWindow* w in NSApp.windows) {
      [existing addObject:[NSValue valueWithNonretainedObject:w]];
    }
    _popupWindowsBefore = existing;
    _popupAwaitSinceMs = NowMs();
    [self beginForeignWindowAdoption];
    __weak DewBrowser* weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
      DewBrowser* child = weakSelf;
      if (child && !child.isClosed) {
        [opener popupChildReady:child];
      }
    });
  }
}

- (void)runAfterCreate {
  // Whether Dew shows the page, for frames that attached before this browser was bound (the print hold).
  [self sendShownStateToFrame:nullptr];
  NSArray* ops = [_afterCreate copy];
  [_afterCreate removeAllObjects];
  for (void (^op)(void) in ops) {
    op();
  }
}

- (void)whenCreated:(void (^)(void))op {
  // A closed browser is never created again: the op runs now, finds no browser and answers its caller (an evaluate,
  // a DevTools call) instead of waiting for good.
  if (_cefBrowser || _closed) {
    op();
  } else {
    [_afterCreate addObject:op];
  }
}

- (BOOL)onDoClose {
  return NO;
}

- (void)onBeforeClose {
  if (_closed) {
    return;
  }
  [self setPopupsInPage:NO];
  [self failPageContent];
  DewEndChromeExtensionPromptsOfBrowser(self.cefIdentifier);  // before _closed: the id is still the page's
  _closed = YES;
  Log("browser %ld closed (requestedByApp=%d)", (long)_handleIdentifier, _closeRequestedByApp);
  _pingID = 0;
  ++_pingDeadline;
  _cefHangCallback = nullptr;
  for (DewPermissionRequest* r in _pendingPermissions) {
    [r dismissFromEngine];
  }
  [_pendingPermissions removeAllObjects];
  [self cancelPendingJSDialog];
  for (DewPromptRequest* r in _pendingMediaPrompts.allObjects) {
    [r cancel];
  }
  [_pendingMediaPrompts removeAllObjects];
  for (auto& it : _devToolsCallbacks) {
    it.second(false, "{\"message\":\"browser closed\"}");
  }
  _devToolsCallbacks.clear();
  _devToolsRegistration = nullptr;
  _routedSessions->Clear();
  [_routedSessionHandlers removeAllObjects];
  [self observeFirstResponder];  // closed: stops observing the window it observed (first responder, occlusion)
  for (id o in _fillObservers) {
    [NSNotificationCenter.defaultCenter removeObserver:o];
  }
  _fillObservers = nil;
  [self detachGhostFromParent];
  [_compositorView removeFromSuperview];
  [_webContentsView removeFromSuperview];
  _compositorView = nil;
  _webContentsView = nil;
  _cefBrowser = nullptr;
  _browserView = nullptr;
  // The handle may outlive the browser (the app releases it later): don't keep its profile alive (a private page's
  // off-the-record context is released once its last browser closed).
  _requestContext = nullptr;
  for (auto& it : _pendingPopups) {
    [it.second.child close:YES];
  }
  _pendingPopups.clear();
  // Asked before the browser was ever created (closed while being made, an aborted popup): answered now, with no browser.
  [self runAfterCreate];
  // The ghost CefWindow (and the Chrome Browser it hosts) normally closes with the browser; some never do (measured:
  // 37 of 120 after a stress run), leaking a Browser + compositor each. Close stragglers explicitly.
  CefRefPtr<CefWindow> ghost = _ghostWindow;
  if (ghost) {
    const long handleId = (long)_handleIdentifier;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      if (!ghost->IsClosed()) {
        Log("browser %ld: ghost window still open 1 s after close; closing it", handleId);
        ghost->Close();
      }
    });
  }
  id<DewBrowserDelegate> delegate = self.delegate;
  if (!_closeRequestedByApp) {
    [delegate browserDidRequestClose:self];
  }
  [delegate browserDidClose:self];
  [_engine unregisterBrowser:self];
}

// MARK: Navigation API

- (void)loadURL:(NSURL*)url {
  if (!url) {
    return;
  }
  DewPumpNoteActivity();  // a navigation starts: the message pump keeps its busy bound for 2 s (DewPumpBound.h)
  url = WithStandIn(url);
  _url = url;
  _chromeMadeFirstPage = NO;
  [self clearError];
  [self endDiscard];
  __weak DewBrowser* weakSelf = self;
  [self whenCreated:^{
    DewBrowser* s = weakSelf;
    if (s && s->_cefBrowser) {
      s->_cefBrowser->GetMainFrame()->LoadURL(ToStd(url.absoluteString));
    }
  }];
}

- (void)goBack {
  DewPumpNoteActivity();  // a navigation starts (DewPumpBound.h)
  [self clearError];
  [self endDiscard];
  if (_cefBrowser) {
    _cefBrowser->GoBack();
  }
}

- (void)goForward {
  DewPumpNoteActivity();  // a navigation starts (DewPumpBound.h)
  [self clearError];
  [self endDiscard];
  if (_cefBrowser) {
    _cefBrowser->GoForward();
  }
}

- (void)goToHistoryOffset:(NSInteger)offset {
  if (offset == 0) {
    [self reloadIgnoringCache:NO];
    return;
  }
  if (offset == -1) {
    [self goBack];
    return;
  }
  if (offset == 1) {
    [self goForward];
    return;
  }
  __weak DewBrowser* weakSelf = self;
  [self executeDevToolsMethod:@"Page.getNavigationHistory"
                   paramsJSON:nil
                   completion:^(NSString* json, NSString* error) {
                     DewBrowser* s = weakSelf;
                     if (!s || !json) {
                       return;
                     }
                     NSDictionary* d = [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding]
                                                                       options:0
                                                                         error:nil];
                     NSInteger current = [d[@"currentIndex"] integerValue];
                     NSArray* entries = d[@"entries"];
                     NSInteger target = current + offset;
                     if (target < 0 || target >= (NSInteger)entries.count) {
                       return;
                     }
                     NSString* params = [NSString stringWithFormat:@"{\"entryId\":%@}", entries[target][@"id"]];
                     [s clearError];
                     [s endDiscard];
                     [s executeDevToolsMethod:@"Page.navigateToHistoryEntry"
                                   paramsJSON:params
                                   completion:^(NSString*, NSString*){
                                   }];
                   }];
}

- (NSInteger)executeJavaScript:(NSString*)script inFramesMatching:(BOOL (^)(NSURL*))match {
  if (!_cefBrowser || _discarded || !match) {
    return 0;
  }
  std::vector<CefString> ids;
  _cefBrowser->GetFrameIdentifiers(ids);
  NSInteger sent = 0;
  const CefString code = ToStd(script ?: @"");
  for (const auto& fid : ids) {
    CefRefPtr<CefFrame> f = _cefBrowser->GetFrameByIdentifier(fid);
    if (!f || !f->IsValid()) {
      continue;
    }
    NSURL* url = ToURL(f->GetURL());
    if (!url || !match(url)) {
      continue;
    }
    f->ExecuteJavaScript(code, "", 0);
    ++sent;
  }
  return sent;
}

- (void)rendererProcessIDsWithCompletion:(void (^)(NSArray<NSNumber*>*))completion {
  std::vector<CefString> ids;
  if (_cefBrowser && !_discarded) {
    _cefBrowser->GetFrameIdentifiers(ids);
  }
  if (ids.empty()) {
    completion(@[]);
    return;
  }
  const int query = ++_nextProcessQuery;
  ProcessQuery& q = _processQueries[query];
  q.completion = completion;
  for (const auto& fid : ids) {
    CefRefPtr<CefFrame> f = _cefBrowser->GetFrameByIdentifier(fid);
    if (!f || !f->IsValid()) {
      continue;
    }
    CefRefPtr<CefProcessMessage> msg = CefProcessMessage::Create(DEW_MSG_PROCESS);
    msg->GetArgumentList()->SetInt(0, query);
    f->SendProcessMessage(PID_RENDERER, msg);
    ++q.pending;
  }
  if (q.pending == 0) {
    [self finishProcessQuery:query];
    return;
  }
  __weak DewBrowser* weakSelf = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    [weakSelf finishProcessQuery:query];
  });
}

- (void)finishProcessQuery:(int)query {
  auto it = _processQueries.find(query);
  if (it == _processQueries.end()) {
    return;
  }
  NSMutableArray<NSNumber*>* pids = [NSMutableArray array];
  for (int pid : it->second.pids) {
    [pids addObject:@(pid)];
  }
  void (^completion)(NSArray<NSNumber*>*) = it->second.completion;
  _processQueries.erase(it);
  if (completion) {
    completion(pids);
  }
}

- (void)navigationHistoryWithCompletion:(void (^)(NSArray<DewNavigationEntry*>*))completion {
  if (!_cefBrowser) {
    completion(@[]);
    return;
  }
  class Visitor : public CefNavigationEntryVisitor {
   public:
    explicit Visitor(void (^done)(NSArray<DewNavigationEntry*>*)) : done_(done), list_([NSMutableArray array]) {}
    ~Visitor() override {
      NSMutableArray* list = list_;
      NSInteger cur = current_;
      for (NSUInteger i = 0; i < list.count; ++i) {
        ((DewNavigationEntry*)list[i]).offset = (NSInteger)i - cur;
      }
      void (^done)(NSArray<DewNavigationEntry*>*) = done_;
      dispatch_async(dispatch_get_main_queue(), ^{
        done(list);
      });
    }
    bool Visit(CefRefPtr<CefNavigationEntry> entry, bool current, int index, int total) override {
      DewNavigationEntry* e = [DewNavigationEntry new];
      e.url = DewBlockedPageShownURL(ToURL(entry->GetURL()));
      e.title = DewBlockedPageShownTitle(ToNS(entry->GetTitle()));
      [list_ addObject:e];
      if (current) {
        current_ = index;
      }
      return true;
    }

   private:
    void (^done_)(NSArray<DewNavigationEntry*>*);
    NSMutableArray* list_;
    NSInteger current_ = 0;
    IMPLEMENT_REFCOUNTING(Visitor);
  };
  _cefBrowser->GetHost()->GetNavigationEntries(new Visitor(completion), false);
}

- (void)reloadIgnoringCache:(BOOL)ignoringCache {
  DewPumpNoteActivity();  // a navigation starts (DewPumpBound.h)
  [self clearError];
  [self endDiscard];
  if (_isCrashed) {
    _isCrashed = NO;
    [self notify:DewStateFieldCrash];
  }
  if (!_cefBrowser) {
    return;
  }
  if (ignoringCache) {
    _cefBrowser->ReloadIgnoreCache();
  } else {
    _cefBrowser->Reload();
  }
}

- (void)retryFailedLoad {
  // No `clearError`: the error card stays until a document commits (`onLoadStartMainFrame`) or the next failure
  // replaces the error (`onLoadError`). Chrome's own retry reloads the main frame the same way.
  if (_errorCode == 0 || _isCrashed || _discarded || !_cefBrowser) {
    return;
  }
  _cefBrowser->Reload();
}

- (void)stopLoading {
  if (_cefBrowser) {
    _cefBrowser->StopLoad();
    [self syncCommittedURL];
  }
}

// OnAddressChange reports the pending URL of browser-initiated navigations; when a load ends without
// committing (stopLoading, cancelled by policy, aborted), state.url must return to the committed URL.
- (void)syncCommittedURL {
  if (!_cefBrowser) {
    return;
  }
  CefRefPtr<CefFrame> main = _cefBrowser->GetMainFrame();
  NSURL* committed = main ? ToURL(main->GetURL()) : nil;
  if (!committed || [committed.absoluteString hasPrefix:@"chrome-error://"] || [committed isEqual:_url]) {
    return;
  }
  if (_errorCode != 0 && [_failedURL isEqual:_url]) {
    return;  // keep showing the failed URL next to the error
  }
  _url = committed;
  NSString* scheme = committed.scheme.lowercaseString;
  _isSecure = [scheme isEqualToString:@"https"] || [scheme isEqualToString:@"wss"];
  [self notify:DewStateFieldURL];
}

// MARK: Find / zoom / audio

- (void)find:(NSString*)text forward:(BOOL)forward matchCase:(BOOL)matchCase findNext:(BOOL)findNext {
  if (!_cefBrowser) {
    return;
  }
  if (!text.length) {
    [self stopFindingClearSelection:YES];
    [self.delegate browser:self findResultCount:0 activeOrdinal:0 final:YES];
    return;
  }
  // CEF's `findNext` is Chrome's `find_match` (`FindTabHelper::StartFinding`), not "step": false only highlights the
  // matches and activates none, so the page had no current match, its first ordinal was 0, and the first step's request
  // went to whatever frame the page had focused (Chrome's first search moves that focus to the active match's frame).
  // Chrome's find bar always passes true: a text other than the session's starts a new session on its first match, the
  // session's text steps. A new search (`findNext` false) for the session's own text is not a step: it changes
  // nothing, as before, when Chromium didn't answer it (the bar's search as it opens can come twice).
  if (!findNext && _findSession && [text isEqualToString:_findSession] && matchCase == _findSessionMatchCase) {
    return;
  }
  _findSession = [text copy];
  _findSessionMatchCase = matchCase;
  _cefBrowser->GetHost()->Find(ToStd(text), forward, matchCase, true);
}

- (void)stopFindingClearSelection:(BOOL)clearSelection {
  _findSession = nil;
  if (_cefBrowser) {
    _cefBrowser->GetHost()->StopFinding(clearSelection);
  }
}

// The engine's own count and active match ordinal (Chrome's find bar shows the same). Before the session's first
// final result the ordinal can be 0 (no match active yet); the find bar shows that as the first.
- (void)onFindResult:(int)count ordinal:(int)ordinal final:(BOOL)isFinal {
  [self.delegate browser:self findResultCount:MAX(count, 0) activeOrdinal:MAX(ordinal, 0) final:isFinal];
}

- (void)setZoomLevel:(double)level {
  __weak DewBrowser* weakSelf = self;
  [self whenCreated:^{
    DewBrowser* s = weakSelf;
    if (!s || !s->_cefBrowser) {
      return;
    }
    s->_cefBrowser->GetHost()->SetZoomLevel(level);
    s->_zoomLevel = level;
    [s notify:DewStateFieldZoom];
    [s topEdgeLayoutChanged];
  }];
}

- (void)refreshZoomLevel {
  if (!_cefBrowser) {
    return;
  }
  double z = _cefBrowser->GetHost()->GetZoomLevel();
  if (fabs(z - _zoomLevel) > 0.0001) {
    _zoomLevel = z;
    [self notify:DewStateFieldZoom];
    [self topEdgeLayoutChanged];
  }
}

- (void)setAudioMuted:(BOOL)muted {
  __weak DewBrowser* weakSelf = self;
  [self whenCreated:^{
    DewBrowser* s = weakSelf;
    if (!s || !s->_cefBrowser) {
      return;
    }
    s->_cefBrowser->GetHost()->SetAudioMuted(muted);
    s->_isMuted = muted;
    [s notify:DewStateFieldAudio];
  }];
}

// MARK: State callbacks

- (void)notify:(DewStateFields)fields {
  if (_closed) {
    return;
  }
  _pendingFields |= fields;
  if (_flushScheduled) {
    return;
  }
  _flushScheduled = YES;
  __weak DewBrowser* weakSelf = self;
  // Coalesce bursts of Chromium callbacks into one delegate call per run-loop turn.
  CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, ^{
    DewBrowser* s = weakSelf;
    if (!s) {
      return;
    }
    s->_flushScheduled = NO;
    DewStateFields f = s->_pendingFields;
    s->_pendingFields = 0;
    if (f && !s->_closed) {
      [s.delegate browser:s didChangeState:f];
    }
  });
  CFRunLoopWakeUp(CFRunLoopGetMain());
}

- (void)clearError {
  if (_errorCode != 0) {
    _errorCode = 0;
    _failedLoadWasPost = NO;
    _errorDescription = nil;
    _failedURL = nil;
    [self notify:DewStateFieldLoading];
  }
}

- (void)onAddressChange:(NSURL*)url {
  if ([url.absoluteString hasPrefix:@"chrome-error://"]) {
    return;
  }
  if (_keepsLoadedURL) {
    if ([url.absoluteString isEqualToString:@"about:blank"]) {
      return;  // the blank it was made at, before the queued load: the address stays the load's
    }
    _keepsLoadedURL = NO;
  }
  BOOL hostChanged = ![url.host isEqualToString:_url.host];
  _url = url;
  NSString* scheme = url.scheme.lowercaseString;
  _isSecure = [scheme isEqualToString:@"https"] || [scheme isEqualToString:@"wss"];
  DewStateFields f = DewStateFieldURL;
  if (_errorCode != 0 && _failedURL && ![_failedURL isEqual:url]) {
    [self clearError];
  }
  if (hostChanged && _faviconURL) {
    _faviconURL = nil;
    _faviconURLFetched = nil;
    f |= DewStateFieldFavicon;
    [self.delegate browser:self didUpdateFavicon:nil];
  }
  f |= [self refreshHistoryState];
  [self notify:f];
}

- (void)onTitleChange:(NSString*)title {
  if ([title isEqualToString:_title]) {
    return;
  }
  _title = [title copy];
  [self notify:DewStateFieldTitle];
}

- (void)onFaviconURLs:(NSArray<NSURL*>*)urls {
  NSURL* best = nil;
  for (NSURL* u in urls) {
    NSString* ext = u.pathExtension.lowercaseString;
    if ([ext isEqualToString:@"svg"]) {
      continue;
    }
    best = u;
    break;
  }
  if (!best) {
    best = urls.firstObject;
  }
  [self fetchFavicon:best];
}

- (void)fetchFavicon:(NSURL*)url {
  if (!url || !_cefBrowser) {
    return;
  }
  if ([url isEqual:_faviconURLFetched]) {
    return;
  }
  _faviconURLFetched = url;
  _faviconURL = url;
  [self notify:DewStateFieldFavicon];
  class Callback : public CefDownloadImageCallback {
   public:
    explicit Callback(DewBrowser* b) : browser_(b) {}
    void OnDownloadImageFinished(const CefString& image_url, int http_status_code, CefRefPtr<CefImage> image) override {
      DewBrowser* b = browser_;
      if (!b || !image || image->IsEmpty()) {
        return;
      }
      NSImage* ns = nil;
      int pw = 0, ph = 0;
      CefRefPtr<CefBinaryValue> png = image->GetAsPNG(2.0f, true, pw, ph);
      if (!png) {
        png = image->GetAsPNG(1.0f, true, pw, ph);
      }
      if (png) {
        NSMutableData* data = [NSMutableData dataWithLength:png->GetSize()];
        png->GetData(data.mutableBytes, data.length, 0);
        ns = [[NSImage alloc] initWithData:data];
        if (ns) {
          ns.size = NSMakeSize(image->GetWidth(), image->GetHeight());
        }
      }
      if (ns && [ToURL(image_url) isEqual:b.faviconURL]) {
        [b.delegate browser:b didUpdateFavicon:ns];
      }
    }

   private:
    __weak DewBrowser* browser_;
    IMPLEMENT_REFCOUNTING(Callback);
  };
  _cefBrowser->GetHost()->DownloadImage(ToStd(url.absoluteString), true, 64, false, new Callback(self));
}

- (void)onFullscreen:(BOOL)fullscreen {
  if (_isFullscreen == fullscreen) {
    return;
  }
  _isFullscreen = fullscreen;
  [self notify:DewStateFieldFullscreen];
}

- (void)onLoadingProgress:(double)progress {
  _progress = progress;
  [self notify:DewStateFieldLoading];
}

// Back / forward from the navigation controller's live position: the current entry (the pending one during a history
// navigation, as Chrome's own toolbar shows it) against the entry count. CEF's canGoBack / canGoForward
// (OnLoadingStateChange, CefBrowserHost::CanGoBack) are recomputed only when loading starts or stops, so a page that
// committed while a load was going on — real pages usually still are when the next one commits, and a slow page keeps
// loading after it — left them stale until the load finished (found: no back after the first navigation; back
// or forward, never both). Called at every loading change, address change and commit. Returns
// DewStateFieldNavigation if they changed.
- (DewStateFields)refreshHistoryState {
  if (!_cefBrowser || _closed) {
    return 0;
  }
  class Visitor : public CefNavigationEntryVisitor {
   public:
    bool Visit(CefRefPtr<CefNavigationEntry>, bool current, int index, int total) override {
      if (!current) {
        return true;
      }
      index_ = index;
      total_ = total;
      return false;
    }
    int index_ = -1, total_ = 0;

   private:
    IMPLEMENT_REFCOUNTING(Visitor);
  };
  // Synchronous: DewBrowser runs on the main thread, CEF's UI thread. No entries yet: nothing to change.
  CefRefPtr<Visitor> visitor = new Visitor();
  _cefBrowser->GetHost()->GetNavigationEntries(visitor, false);
  if (visitor->index_ < 0) {
    return 0;
  }
  const BOOL back = visitor->index_ > 0, forward = visitor->index_ < visitor->total_ - 1;
  if (_canGoBack == back && _canGoForward == forward) {
    return 0;
  }
  _canGoBack = back;
  _canGoForward = forward;
  return DewStateFieldNavigation;
}

- (void)onLoadingState:(BOOL)loading canGoBack:(BOOL)back canGoForward:(BOOL)forward {
  DewStateFields f = 0;
  if (loading && _discarded) {
    // The page's old error goes first, while it still reads as freed (a report of it never looks like a load that
    // ended), then it's loading.
    [self clearError];  // an error the page had before it was freed isn't this load's
    _discarded = NO;
    _evictedForMemory = NO;
    f |= DewStateFieldDiscard;
  }
  if (_isLoading != loading) {
    _isLoading = loading;
    if (!loading && _topEdgeProvisional) {
      [self requestTopSample:0.25];  // a held provisional sample is replaced by one taken now the page has loaded
    }
    f |= DewStateFieldLoading;
    if (!loading) {
      _progress = 1.0;
      // A navigation that ended without committing or failing (stopped, a download, a 204) is over too.
      f |= [self endPendingNavigation];
      [self refreshZoomLevel];
      [self syncCommittedURL];
      if (!_faviconURLFetched && _url && ([_url.scheme isEqualToString:@"http"] || [_url.scheme isEqualToString:@"https"])) {
        NSURL* ico = [NSURL URLWithString:@"/favicon.ico" relativeToURL:_url].absoluteURL;
        [self fetchFavicon:ico];
      }
    }
  }
  if (_canGoBack != back || _canGoForward != forward) {
    _canGoBack = back;
    _canGoForward = forward;
    f |= DewStateFieldNavigation;
  }
  f |= [self refreshHistoryState];
  if (loading && _isCrashed) {
    _isCrashed = NO;
    f |= DewStateFieldCrash;
  }
  if (f) {
    [self notify:f];
  }
}

- (void)onLoadStartMainFrame:(NSURL*)documentURL {
  [self endDiscard];
  _awaitingDocument = NO;
  // A document committed: an error shown for this page is over. Chromium's own retry of an error page (auto-reload) and
  // any later load of the failed address commit without Dew asking, and `onAddressChange` clears only for another
  // address. CEF never reports an error page's commit here (`OnLoadError` alone); chrome-error:// is never taken for one.
  if (![documentURL.scheme.lowercaseString isEqualToString:@"chrome-error"]) {
    [self clearError];
  }
  [self mainDocumentCommitted:documentURL];
  ++_documentGeneration;  // a screenshot of the previous document must never recolour this one
  ++_topSamplePump;  // a pending deadline belongs to the previous document
  ++_topSampleRefresh;
  _topSampleWanted = NO;
  _topSampleNotBefore = 0;
  _topSampleFailures = 0;
  _topDirty = NO;
  _lastDirtyAt = 0;
  ++_churnEndCheck;
  _pageScrollSettled = YES;
  _topSignature = nil;
  _acceptedSignature = nil;
  _topChurnInterval = 1.0;
  _documentURL = documentURL;
  _topEdgePageURL = nil;
  _topSampleGeometryRetries = 0;
  // Unknown until the new document reports it (it may open scrolled: a restored position, an anchor).
  _pageScrolledFromTop = NO;
  _scrollStateKnown = NO;
  ++_activityGeneration;
  // The new document's first report binds it (DEW_MSG_COLORS).
  _colorDocument = nil;
  // The previous document's colours go before anyone hears of the new one (the top bar's band holds on what it shows).
  _scrollbarGutter = 0;
  if (_themeColor || _pageTopColor || _pageBackgroundColor || _topEdge || _topEdgeSampled || _underBarColor || _underBarTop) {
    _themeColor = nil;
    _pageTopColor = nil;
    _topEdge = nil;
    _topEdgeSampled = NO;
    _pageBackgroundColor = nil;
    _underBarColor = nil;
    _underBarTop = NO;
    _pageBackgroundDefault = NO;
    _topKey = nil;
    _acceptedTopKey = nil;
    _topEdgeProvisional = NO;
    [self notify:DewStateFieldColors];
  }
  [self.delegate browserDidStartMainDocument:self];
  _editableFrames.clear();
  _contentMIMEType = nil;
  if (DewStateFields history = [self refreshHistoryState]) {
    [self notify:history];  // the new page committed: its place in the history
  }
  if (_isEditableFocused) {
    _isEditableFocused = NO;
    [self notify:DewStateFieldFocus];
  }
}

// MARK: Main content (additive: none of this touches isLoading, progress, the error or the top-colour sampling)

/// Ends a pending main-frame navigation; returns DewStateFieldContent if there was one.
- (DewStateFields)endPendingNavigation {
  if (!_navigationPendingSince) {
    return 0;
  }
  _navigationPendingSince = nil;
  _pendingNavigationURL = nil;
  return DewStateFieldContent;
}

/// A new document generation without its main content yet (a commit, a failure, a renderer exit), ending a pending
/// navigation unless `keepPending`; returns DewStateFieldContent if anything changed.
- (DewStateFields)resetMainContentKeepingPending:(BOOL)keepPending {
  ++_contentGeneration;
  DewStateFields f = keepPending ? 0 : [self endPendingNavigation];
  if (_mainContentLoadedAt) {
    _mainContentLoadedAt = nil;
    f |= DewStateFieldContent;
  }
  return f;
}

- (DewStateFields)resetMainContent {
  return [self resetMainContentKeepingPending:NO];
}

/// A main-frame document committed: asks its renderer to say when the document current there now reaches
/// DOMContentLoaded (the helper answers at once if it already has). The commit's generation goes with the question and
/// comes back with the answer, so a late answer about the previous document is dropped (`DEW_MSG_CONTENT`). A new
/// browser's about:blank commits while its first real navigation is already under way: that one stays pending (else
/// the blank page would count as the page's content).
- (void)mainDocumentCommitted:(NSURL*)documentURL {
  [self callOffPing];  // asked of the previous document: its answer may never come
  if (_mainRendererPID && [self currentMainRendererPID] == 0) {
    _mainRendererPID = 0;  // another main frame (another renderer): its pid isn't known yet
    _mainRendererFrame.clear();
  }
  // Asked now: Reload needs it to end that renderer. A page that sticks before DOMContentLoaded can usually still be
  // ended in place (when this answer comes before its scripts stick); otherwise Reload recreates it.
  [self askMainRendererPIDIfUnknown];
  const BOOL blankBeforePending = [documentURL.absoluteString hasPrefix:@"about:blank"] && _pendingNavigationURL &&
                                  ![_pendingNavigationURL.absoluteString hasPrefix:@"about:blank"];
  if (DewStateFields f = [self resetMainContentKeepingPending:blankBeforePending]) {
    [self notify:f];
  }
  CefRefPtr<CefFrame> main = _cefBrowser ? _cefBrowser->GetMainFrame() : nullptr;
  if (main) {
    CefRefPtr<CefProcessMessage> msg = CefProcessMessage::Create(DEW_MSG_CONTENT);
    msg->GetArgumentList()->SetInt(0, (int)_contentGeneration);
    main->SendProcessMessage(PID_RENDERER, msg);
  }
}

- (void)mainContentLoaded {
  if (_mainContentLoadedAt || _errorCode != 0) {
    return;
  }
  _mainContentLoadedAt = [NSDate date];
  [self notify:DewStateFieldContent];
}

- (void)onMainFrameNavigationStarted:(NSURL*)url redirect:(BOOL)redirect post:(BOOL)post {
  _chromeMadeFirstPage = NO;
  if (![url.absoluteString isEqualToString:@"about:blank"]) {
    _openedForChromeNewTabPage = NO;  // on its way somewhere (an extension's tabs.update): no longer a blank anchor tab
  }
  _pendingNavigationURL = url;
  _lastNavigationIsPost = post;  // a redirect can turn a POST into a GET (302, 303)
  if (_navigationPendingSince && redirect) {
    return;  // the same navigation, redirected
  }
  _navigationPendingSince = [NSDate date];
  [self notify:DewStateFieldContent];
}

/// A main-frame navigation ended with ERR_ABORTED (it became a download, `OnBeforeBrowse` cancelled its redirect, another
/// navigation replaced it): no error and no commit, so it's no longer pending, unless the abort is an older navigation's
/// (a replaced one's abort can come after its replacement started: that one stays pending).
- (void)onMainFrameNavigationAborted:(NSURL*)url {
  if (url && _pendingNavigationURL && [url isEqual:_pendingNavigationURL]) {
    if (DewStateFields f = [self endPendingNavigation]) {
      [self notify:f];
    }
  }
}

/// The current main frame's document finished loading: its DOMContentLoaded is behind it (a document without the
/// helper's script, one back from the back-forward cache). Never an error page's load: its `OnLoadError` came first and
/// the error stays until the next commit (`mainContentLoaded`); its frame can report the failed address.
- (void)onMainFrameLoadEnded:(CefRefPtr<CefFrame>)frame {
  CefRefPtr<CefFrame> main = _cefBrowser ? _cefBrowser->GetMainFrame() : nullptr;
  if (!frame || !main || frame->GetIdentifier().ToString() != main->GetIdentifier().ToString() ||
      [ToURL(main->GetURL()).scheme.lowercaseString isEqualToString:@"chrome-error"]) {
    return;
  }
  [self mainContentLoaded];
}

- (void)onLoadEndMainFrame:(int)httpStatus {
  [self askMainRendererPIDIfUnknown];
  [self observeContentFrames];  // a cross-process navigation brings a new RWHV
  [self scheduleContentFill];
  // The first frame of the new page may not be on the surface yet at 0.25 s: sample again once it has painted.
  // (A rendered-strip fallback, fromSurface:false, hit a CHECK in CefDevToolsController with DevTools open.)
  [self scheduleTopColorSample:0.25];
  const NSUInteger generation = _documentGeneration;
  __weak DewBrowser* weakSelf = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    DewBrowser* s = weakSelf;
    if (s && s->_documentGeneration == generation) {
      // A document the colour observer doesn't run in never reports its scroll: take it as at its top, as before.
      s->_scrollStateKnown = YES;
      [s scheduleTopColorSample:0];
    }
  });
  // Its canvas: with no report taken 1.5 s after the load (about:blank, chrome://, extension pages, a renderer
  // without the observer), the previous page's colour goes (`updateHostBackground`); a report later sets it again. The
  // observer sends twice after a load (`reportTwice`), so one that raced ahead of the load start is followed by another.
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    DewBrowser* s = weakSelf;
    if (s && s->_documentGeneration == generation && s->_canvasColor && s->_canvasColorDocument != generation) {
      s->_canvasColor = nil;
      [s updateHostBackground];
    }
  });
  if (_webContentsView.superview != _container || _compositorView.superview != _container) {
    [self tryReparent];
  }
}

- (void)onLoadError:(int)code text:(NSString*)text url:(NSURL*)url {
  _awaitingDocument = NO;  // the error page is what's shown now
  _errorCode = code;
  NSString* desc = text;
  if ([desc hasPrefix:@"net::"]) {
    desc = [desc substringFromIndex:5];
  }
  _errorDescription = desc;
  _failedURL = url;
  _failedLoadWasPost = _lastNavigationIsPost;  // the last main-frame navigation is the one that failed
  ++_loadFailureCount;
  [self notify:DewStateFieldLoading | [self resetMainContent]];
}

- (void)onMainFrameNavigationCancelled {
  [self.delegate browserDidCancelMainFrameNavigation:self];
}

- (void)onRenderProcessTerminated:(int)status {
  if (_discarded) {
    // Freed in place: no document to lose (the renderer it shared with another page went); it loads again when shown.
    Log("browser %ld: renderer gone while freed in place (status %d): not a crash", (long)_handleIdentifier, status);
    return;
  }
  // 6 is CEF 158's TS_EVICTED_FOR_MEMORY (named by number so CEF 156's headers, which lack it, still build).
  static const int kEvictedForMemory = 6;
  if (status == kEvictedForMemory && !_active && !_isCrashed) {
    // Ended for memory while hidden: freed, as Chrome discards such a tab instead of showing a sad tab; it loads again
    // when shown.
    Log("browser %ld: renderer evicted for memory while hidden: freed, reloads when shown", (long)_handleIdentifier);
    [self callOffPing];  // a page reported stuck before it was hidden isn't any more (the app's card goes)
    _mainRendererPID = 0;
    _mainRendererFrame.clear();
    _evictedForMemory = YES;
    _evictReloadAsked = NO;
    [self markDiscarded];
    return;
  }
  static NSString* const names[] = {@"abnormal",      @"killed",           @"crashed",           @"oom",
                                    @"launch-failed", @"integrity-failure", @"evicted-for-memory"};
  NSString* reason = (status >= 0 && status < 7) ? names[status] : [NSString stringWithFormat:@"status-%d", status];
  const int rendererPID = [self currentMainRendererPID];
  // Its renderer is one Dew ended; or, not knowing its pid, killed moments after Dew ended one (a page sharing it
  // whose answer hadn't come yet).
  if ((rendererPID && DewRendererEndedOnPurpose(rendererPID)) || (!rendererPID && status == 1 && DewRendererEndedRecently(2))) {
    reason = @"ended-stuck";  // RenderTermination.endedStuck: Dew ended it for a stuck page, maybe another one
  }
  Log("browser %ld: renderer gone (%s, pid %d)", (long)_handleIdentifier, reason.UTF8String, rendererPID);
  _isCrashed = YES;
  _capCamera = _capMic = _capScreen = NO;
  // Its stuck spell, if any, ends with it (the app forgets it at the crash).
  _pingID = 0;
  _inputSincePing = NO;
  ++_pingDeadline;
  _awaitingHangAnswer = _toldUnresponsive = NO;
  _mainRendererPID = 0;
  _mainRendererFrame.clear();
  _cefHangCallback = nullptr;
  __weak DewBrowser* weakSelf = self;
  dispatch_async(dispatch_get_main_queue(), ^{
    DewBrowser* s = weakSelf;
    if (s && !s->_closed) {
      [s.delegate browser:s renderProcessTerminated:reason];
    }
  });
  _isLoading = NO;
  _editableFrames.clear();
  _mediaFrames.clear();
  _isAudible = NO;
  // Its frames are gone, video and Picture in Picture with them (as when freed in place, -markDiscarded): nothing holds
  // captures back, and the camera / microphone / screen it was using are told as off.
  _hasVideo = NO;
  _hasProtectedVideo = NO;
  _isInPictureInPicture = NO;
  _isEditableFocused = NO;
  [self clearMediaSession];
  [self notify:DewStateFieldCrash | DewStateFieldLoading | DewStateFieldAudio | DewStateFieldMedia | DewStateFieldFocus |
               DewStateFieldCapture | [self resetMainContent]];
}

// MARK: Popups in the page (Chromium patch 0011)

- (BOOL)setPopupsInPage:(BOOL)on {
  const dew::PopupsInPageExports& e = dew::PopupsInPage();
  if (!e.hold) {
    return NO;
  }
  if (!on) {
    if (_popupsInPageHold > 0) {
      e.release(_popupsInPageHold);
    }
    _popupsInPageHold = 0;
    return YES;
  }
  if (_popupsInPageHold > 0) {
    return YES;
  }
  if (_closed || !_cefBrowser) {
    return NO;
  }
  const int hold = e.hold(_cefBrowser->GetIdentifier());
  _popupsInPageHold = hold > 0 ? hold : 0;
  return hold > 0;
}

// MARK: Page content (Chromium patch 0012)

namespace {
// The export's callbacks by number, with the browser that asked: one that comes after its browser closed finds nothing
// (the close answered it), and one Chromium never calls is answered at the close.
struct PageContentCallback {
  NSInteger browser = 0;
  void (^completion)(NSData*, double, NSString*) = nil;
};

std::map<intptr_t, PageContentCallback>& PageContentCallbacks() {
  static std::map<intptr_t, PageContentCallback> callbacks;
  return callbacks;
}

void PageContentDone(void* context, const char* data, size_t size, double ms, const char* error) {
  auto& callbacks = PageContentCallbacks();
  auto it = callbacks.find(reinterpret_cast<intptr_t>(context));
  if (it == callbacks.end()) {
    return;
  }
  void (^completion)(NSData*, double, NSString*) = it->second.completion;
  callbacks.erase(it);
  completion(data ? [NSData dataWithBytes:data length:size] : nil, ms, error ? (@(error) ?: @"page content failed") : nil);
}
}  // namespace

- (BOOL)pageContentWithFlags:(int)flags
                  completion:(void (^)(NSData* _Nullable, double, NSString* _Nullable))completion {
  const dew::PageContentExports& e = dew::PageContent();
  if (!e.get || _closed || !_cefBrowser) {
    return NO;
  }
  static intptr_t next = 0;
  const intptr_t number = ++next;
  PageContentCallbacks()[number] = {_handleIdentifier, [completion copy]};
  if (e.get(_cefBrowser->GetIdentifier(), flags, PageContentDone, reinterpret_cast<void*>(number)) != 1) {
    PageContentCallbacks().erase(number);
    return NO;
  }
  return YES;
}

// Page content asked for and not answered yet: answered now, so nothing waits on (or holds) a closed page.
- (void)failPageContent {
  auto& callbacks = PageContentCallbacks();
  std::vector<void (^)(NSData*, double, NSString*)> pending;
  for (auto it = callbacks.begin(); it != callbacks.end();) {
    if (it->second.browser == _handleIdentifier) {
      pending.push_back(it->second.completion);
      it = callbacks.erase(it);
    } else {
      ++it;
    }
  }
  for (auto completion : pending) {
    completion(nil, 0, @"the page closed");
  }
}

// MARK: Discard (Chromium patch 0009)

// Frees the hidden page in place: content drops its frames (and its renderer, once nothing else uses it) and keeps the
// history with each entry's page state (scroll position, form fields). The page loads its current entry again once
// shown (content's NavigationController::SetActive) or on -reloadIfDiscarded.
- (BOOL)discard {
  const dew::PageDiscardExports& e = dew::PageDiscard();
  if (_closed || !_cefBrowser || !e.discard || _active || _isCrashed) {
    return NO;  // a crashed page has no renderer to free; it's reloaded when shown
  }
  if (_discarded) {
    return YES;
  }
  const int result = e.discard(_cefBrowser->GetIdentifier());
  if (result != 1) {
    Log("browser %ld: discard refused (%d)", (long)_handleIdentifier, result);
    return NO;
  }
  Log("browser %ld: discarded, history kept", (long)_handleIdentifier);
  [self markDiscarded];
  return YES;
}

// The page has no document until it loads again: per-document state goes, nothing is measured meanwhile.
- (void)markDiscarded {
  _discarded = YES;
  _awaitingDocument = YES;
  ++_documentGeneration;  // a capture of the freed document never lands on the page
  ++_topSamplePump;
  _topSampleWanted = NO;
  _isLoading = NO;
  _editableFrames.clear();
  _mediaFrames.clear();
  _isAudible = NO;
  _hasVideo = NO;
  _hasProtectedVideo = NO;
  _isInPictureInPicture = NO;
  _isEditableFocused = NO;
  [self clearMediaSession];
  _capCamera = _capMic = _capScreen = NO;
  // No main content either (a later answer about the freed document is dropped: its generation is gone).
  [self notify:DewStateFieldDiscard | DewStateFieldLoading | DewStateFieldAudio | DewStateFieldMedia | DewStateFieldFocus |
               DewStateFieldCapture | [self resetMainContent]];
}

// Discarded without -discard (Chromium patch 0009 turns Chrome's own discards off: a safety net).
- (BOOL)discardedElsewhere {
  const dew::PageDiscardExports& e = dew::PageDiscard();
  return _cefBrowser && !_closed && e.wasDiscarded && e.wasDiscarded(_cefBrowser->GetIdentifier()) == 1;
}

- (void)reloadIfDiscarded {
  const dew::PageDiscardExports& e = dew::PageDiscard();
  if (_discarded && _evictedForMemory && _cefBrowser && !_closed) {
    // The flag stays until the load starts (-endDiscard): a reload that doesn't start (a form resubmission declined)
    // is asked again the next time the page shows, not on every visibility sync meanwhile.
    if (_evictReloadAsked) {
      return;
    }
    _evictReloadAsked = YES;
    if (!_active) {
      // Asked while hidden: it counts for the show that follows in this turn (a switch asks just before it shows the
      // page), not for a later one (a `dew` command asked for a hidden page: if its reload didn't start, showing it
      // asks again).
      __weak DewBrowser* weakSelf = self;
      dispatch_async(dispatch_get_main_queue(), ^{
        DewBrowser* s = weakSelf;
        if (s && !s->_active) {
          s->_evictReloadAsked = NO;
        }
      });
    }
    [self clearError];  // an error the page had before it was freed isn't this load's
    _cefBrowser->Reload();
    return;
  }
  if (_discarded && _cefBrowser && !_closed && e.loadIfNecessary) {
    [self clearError];  // an error the page had before it was freed isn't this load's
    e.loadIfNecessary(_cefBrowser->GetIdentifier());
  }
}

// A navigation or a load started: the page has (or is getting) a document again.
- (void)endDiscard {
  _evictedForMemory = NO;
  if (_discarded) {
    _discarded = NO;
    [self notify:DewStateFieldDiscard];
  }
}

- (void)onMediaAccessVideo:(BOOL)video audio:(BOOL)audio {
  Log("browser %ld media access video=%d audio=%d granted=0x%lx", (long)_handleIdentifier, video, audio,
      (unsigned long)_grantedMedia);
  BOOL screen = video && (_grantedMedia & DewMediaScreenVideo);
  BOOL camera = video && ((_grantedMedia & DewMediaCamera) || !(_grantedMedia & DewMediaScreenVideo));
  BOOL mic = audio;
  if (!video) {
    _grantedMedia &= ~(DewMediaCamera | DewMediaScreenVideo);
  }
  if (!audio) {
    _grantedMedia &= ~(DewMediaMicrophone | DewMediaScreenAudio);
  }
  if (camera != _capCamera || mic != _capMic || screen != _capScreen) {
    _capCamera = camera;
    _capMic = mic;
    _capScreen = screen;
    [self notify:DewStateFieldCapture];
  }
}

- (void)noteMediaGranted:(DewMediaKinds)kinds {
  _grantedMedia |= kinds;
}

- (void)onStatusMessage:(NSString*)text {
  NSURL* url = text.length ? [NSURL URLWithString:text] : nil;
  if ((url == nil && _hoverURL == nil) || [url isEqual:_hoverURL]) {
    return;
  }
  _hoverURL = url;
  [self.delegate browser:self didHoverLink:url];
}

- (void)onPrompt:(DewPromptRequest*)request {
  if (request.kind == DewPromptKindFileChooser && _pendingFileChooserPath) {
    NSString* path = _pendingFileChooserPath;
    _pendingFileChooserPath = nil;
    [request respondFileURLs:@[ [NSURL fileURLWithPath:path] ]];
    return;
  }
  id<DewBrowserDelegate> d = self.delegate;
  if (!d || _closed) {
    [request cancel];
    return;
  }
  if (request.kind == DewPromptKindMediaCapture) {
    [_pendingMediaPrompts addObject:request];
  }
  [d browser:self requestsPrompt:request];
}

- (DewNavigationPolicy)decidePolicyForURL:(NSURL*)url
                             isMainFrame:(BOOL)main
                             userGesture:(BOOL)gesture
                              isRedirect:(BOOL)redirect
                              transition:(NSString*)transition {
  id<DewBrowserDelegate> d = self.delegate;
  if (!d || !url) {
    return DewNavigationPolicyAllow;
  }
  return [d browser:self
      decidePolicyForURL:DewBlockedPageShownURL(url) ?: url
             isMainFrame:main
             userGesture:gesture
              isRedirect:redirect
              transition:transition];
}

// MARK: Renderer messages

static NSColor* ParseCSSColor(NSString* s) {
  if (!s.length) {
    return nil;
  }
  NSScanner* sc = [NSScanner scannerWithString:s];
  double r = 0, g = 0, b = 0, a = 1;
  if ([s hasPrefix:@"rgb"]) {
    NSCharacterSet* skip = [NSCharacterSet characterSetWithCharactersInString:@"rgba(), /"];
    sc.charactersToBeSkipped = skip;
    [sc scanDouble:&r];
    [sc scanDouble:&g];
    [sc scanDouble:&b];
    if (![sc scanDouble:&a]) {
      a = 1;
    }
    return [NSColor colorWithSRGBRed:r / 255.0 green:g / 255.0 blue:b / 255.0 alpha:a];
  }
  if ([s hasPrefix:@"#"] && (s.length == 7 || s.length == 9)) {
    unsigned int v = 0;
    [[NSScanner scannerWithString:[s substringWithRange:NSMakeRange(1, 6)]] scanHexInt:&v];
    return [NSColor colorWithSRGBRed:((v >> 16) & 0xff) / 255.0 green:((v >> 8) & 0xff) / 255.0 blue:(v & 0xff) / 255.0 alpha:1];
  }
  return nil;
}

- (void)onProcessMessage:(const std::string&)name args:(CefRefPtr<CefListValue>)args frame:(CefRefPtr<CefFrame>)frame {
  std::string frameId = frame ? frame->GetIdentifier().ToString() : std::string();
  if (name == DEW_MSG_SCRIPT) {
    if (!args || args->GetSize() < 2) {
      return;
    }
    if (args->GetString(0).ToString() == "__dew.install" && frame && frame->IsMain() &&
        [ToURL(frame->GetURL()).host isEqualToString:@"chromewebstore.google.com"]) {
      [self webStoreInstallRequested:ToNS(args->GetString(1))];
      return;
    }
    if (args->GetString(0).ToString() == "__dew.installEnded" && frame && frame->IsMain() &&
        [ToURL(frame->GetURL()).host isEqualToString:@"chromewebstore.google.com"]) {
      // Chrome's beginInstallWithManifest3 answered (after its dialog, or refusing before showing one).
      Log("webstore: the page's install call ended (%s)", args->GetString(1).ToString().c_str());
      [self endInstallDialogSearch];
      return;
    }
    NSURL* origin = nil;
    if (frame) {
      NSURL* fu = ToURL(frame->GetURL());
      if (fu.scheme && fu.host) {
        NSURLComponents* c = [NSURLComponents new];
        c.scheme = fu.scheme;
        c.host = fu.host;
        c.port = fu.port;
        origin = c.URL;
      } else {
        origin = fu;
      }
    }
    [self.delegate browser:self
        didReceiveScriptMessage:ToNS(args->GetString(0))
                           body:ToNS(args->GetString(1))
                         origin:origin
                    isMainFrame:frame ? frame->IsMain() : YES];
  } else if (name == DEW_MSG_FOCUS) {
    bool editable = args && args->GetSize() > 0 && args->GetBool(0);
    if (editable) {
      _editableFrames.insert(frameId);
    } else {
      _editableFrames.erase(frameId);
    }
    BOOL now = !_editableFrames.empty();
    if (editable) {
      [self leaseExtensionsTyping:NO];
    }
    if (now != _isEditableFocused) {
      _isEditableFocused = now;
      [self notify:DewStateFieldFocus];
    }
  } else if (name == DEW_MSG_EDITED) {
    [self.delegate browserUserDidEdit:self];
  } else if (name == DEW_MSG_NATIVE_FORM_SIGNAL) {
    if (args && args->GetSize() >= 1) {
      NSString* state = ToNS(args->GetString(0));
      if (![state isEqualToString:_nativeFormSignalRenderer]) {
        Log("engine: native form signal in the renderer: %s", state.UTF8String);
      }
      _nativeFormSignalRenderer = state;
    }
  } else if (name == DEW_MSG_PING) {
    CefRefPtr<CefFrame> main = _cefBrowser ? _cefBrowser->GetMainFrame() : nullptr;
    if (args && args->GetSize() >= 2 && frame && main && frame->GetIdentifier().ToString() == main->GetIdentifier().ToString()) {
      [self learnMainRendererPID:args->GetInt(1) frame:frame];
      [self pingAnswered:args->GetInt(0)];
    }
  } else if (name == DEW_MSG_CONTENT) {
    // The main frame's document that was current when its commit's generation reached the renderer has reached
    // DOMContentLoaded: taken only from the current main frame, for the current generation, with no error shown.
    CefRefPtr<CefFrame> main = _cefBrowser ? _cefBrowser->GetMainFrame() : nullptr;
    if (args && args->GetSize() >= 2 && frame && main && frame->GetIdentifier().ToString() == main->GetIdentifier().ToString()) {
      [self learnMainRendererPID:args->GetInt(1) frame:frame];
    }
    if (!args || args->GetSize() < 1 || !frame || !main || _awaitingDocument ||
        frame->GetIdentifier().ToString() != main->GetIdentifier().ToString() || args->GetInt(0) != (int)_contentGeneration) {
      return;  // (freed in place, no document committed since: the empty document's never counts)
    }
    [self mainContentLoaded];
  } else if (name == DEW_MSG_PROCESS) {
    if (!args || args->GetSize() < 2) {
      return;
    }
    auto it = _processQueries.find(args->GetInt(0));
    if (it == _processQueries.end()) {
      return;
    }
    it->second.pids.insert(args->GetInt(1));
    if (it->second.pending > 0 && --it->second.pending == 0) {
      [self finishProcessQuery:args->GetInt(0)];
    }
  } else if (name == DEW_MSG_MEDIA) {
    if (!args || args->GetSize() < 3) {
      return;
    }
    _mediaFrames[frameId] = {args->GetBool(0), args->GetBool(1), args->GetBool(2), args->GetSize() > 3 && args->GetBool(3)};
    [self recomputeMedia];
    // What kept the page's media from playing (kMediaObserver: an element's error, a key system's refusal), with the
    // frame's site. A private page's stays out of the log.
    if (args->GetSize() > 5 && !IsOffTheRecord(self, _cefBrowser)) {
      const std::string error = args->GetString(5).ToString();
      if (!error.empty()) {
        NSURL* url = frame ? ToURL(frame->GetURL()) : nil;
        Log("media error (%s): %s", (url.host ?: @"?").UTF8String, error.c_str());
      }
    }
    const std::string session = args->GetSize() > 4 ? args->GetString(4).ToString() : std::string();
    if (session.empty()) {
      _mediaSessionFrames.erase(frameId);
    } else {
      MediaSessionFrame& f = _mediaSessionFrames[frameId];
      const bool playing = session.rfind("{\"p\":1", 0) == 0;  // as the observer writes it (JSON.stringify, "p" first)
      if (playing && !f.playing) {
        f.started = ++_mediaSessionStarts;
      }
      f.playing = playing;
      f.json = session;
    }
    [self recomputeMediaSession];
  } else if (name == DEW_MSG_COLORS) {
    // A freed page's empty document (still in a renderer another page uses) reports too: never its colours.
    if (!args || args->GetSize() < 2 || (frame && !frame->IsMain()) || _awaitingDocument) {
      return;
    }
    // Only the current main frame's, and of one document: the first report taken since the main frame's load start
    // binds its document's id, and a report of another (a page just left: its timer firing after the next one's load
    // start) is dropped whole, theme, scroll and signature too.
    CefRefPtr<CefFrame> main = _cefBrowser ? _cefBrowser->GetMainFrame() : nullptr;
    NSString* doc = args->GetSize() > 13 ? ToNS(args->GetString(13)) : @"";
    if ((frame && main && frame->GetIdentifier().ToString() != main->GetIdentifier().ToString()) ||
        (doc.length && _colorDocument && ![doc isEqualToString:_colorDocument])) {
      return;
    }
    if (doc.length && !_colorDocument) {
      _colorDocument = doc;
    }
    ++_pageColorReportCount;
    if (args->GetSize() > 8 && args->GetString(8).ToString() == "dirty") {
      const NSTimeInterval now = DewUptime();
      if (now - _lastDirtyAt > 1.0) {
        _topChurnSince = now;
        _topChurnInterval = 1.0;  // a new run of changes starts at a capture a second
      }
      _lastDirtyAt = now;
      if ([self topChurning]) {
        // Changing all the time: sampled at the capture limit as it goes (see topChurning), and verified once it stops.
        const NSUInteger check = ++_churnEndCheck;
        const NSUInteger document = _documentGeneration;
        __weak DewBrowser* weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.1 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
          DewBrowser* s = weakSelf;
          if (s && s->_churnEndCheck == check && s->_documentGeneration == document && ![s topChurning]) {
            [s requestTopSample:0];
          }
        });
        return;
      }
      // Something at the page's top just changed: a capture under way is stale, and none is taken until the new
      // signature arrives (within 250 ms) and says whether one is needed.
      ++_activityGeneration;
      _topDirty = YES;
      _topDirtyAt = now;
      // Its report is due within 250 ms; should it never come, the flag lapses (see topSamplingAllowed).
      __weak DewBrowser* weakSelf = self;
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.05 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [weakSelf pumpTopSample];
      });
      return;
    }
    NSColor* theme = ParseCSSColor(ToNS(args->GetString(0)));
    NSColor* bg = ParseCSSColor(ToNS(args->GetString(1)));
    if (args->GetSize() > 2) {
      NSString* mime = ToNS(args->GetString(2));
      if (mime.length && ![mime isEqualToString:_contentMIMEType]) {
        _contentMIMEType = mime;
        [self notify:DewStateFieldLoading];
      }
    }
    if (args->GetSize() > 3) {
      const double gutter = ToNS(args->GetString(3)).doubleValue;
      _scrollbarGutter = std::isfinite(gutter) ? MAX(-200.0, MIN(200.0, gutter)) : 0;
    }
    BOOL changed = ![theme isEqual:_themeColor] || ![bg isEqual:_pageBackgroundColor];
    // The default canvas (the page sets no background): Magic's fallback; the band never takes it.
    const BOOL bgDefault = args->GetSize() > 10 && args->GetString(10).ToString() == "0";
    changed |= bgDefault != _pageBackgroundDefault;
    _pageBackgroundDefault = bgDefault;
    BOOL wanted = NO;
    if (args->GetSize() > 4) {
      const BOOL scrolled = args->GetString(4).ToString() == "0";
      const BOOL settled = args->GetSize() <= 5 || args->GetString(5).ToString() != "0";
      NSString* signature = args->GetSize() > 6 ? ToNS(args->GetString(6)) : @"";
      const BOOL reusable = args->GetSize() > 7 && args->GetString(7).ToString() == "1";
      if (!_scrollStateKnown || scrolled != _pageScrolledFromTop || settled != _pageScrollSettled ||
          (signature.length && ![signature isEqualToString:_topSignature ?: @""] && ![self topChurning])) {
        ++_activityGeneration;  // moved, or the top changed: a capture under way is stale
      }
      changed |= scrolled != _pageScrolledFromTop;
      _pageScrolledFromTop = scrolled;
      // What's under the bar. At the top, the key of what's there (taken with the next capture). Scrolled, the key of
      // what's under the bar now and its colour once it's settled under it: the accepted capture's key again means its
      // look is what's there (a header still in view, a sticky one); else the colour; else unknown. The band follows it
      // as the page moves.
      NSString* key = args->GetSize() > 9 ? ToNS(args->GetString(9)) : @"";
      NSString* agreed = args->GetSize() > 11 ? ToNS(args->GetString(11)) : @"";
      BOOL underTop = NO;
      NSColor* underColor = nil;
      if (!scrolled) {
        if (key.length) {
          _topKey = key;
        }
      } else {
        underTop = key.length > 0 && [key isEqualToString:_acceptedTopKey ?: @""];
        underColor = underTop ? nil : ParseCSSColor(agreed);
      }
      if (underTop != _underBarTop || !(underColor == _underBarColor || [underColor isEqual:_underBarColor])) {
        _underBarTop = underTop;
        _underBarColor = underColor;
        changed = YES;
      }
      // A scroll that ended: told on its own field (the colours above are unchanged by it).
      const BOOL scrollEnded = _scrollStateKnown && settled && !_pageScrollSettled;
      if (scrollEnded) {
        ++_scrollSettles;
      }
      _pageScrollSettled = settled;
      _scrollStateKnown = YES;
      if (scrollEnded) {
        [self notify:DewStateFieldScroll];
      }
      _topDirty = NO;
      if (signature.length) {
        _topSignature = signature;
        _topReusable = reusable;
      }
      // Settled at the top: measure, unless the accepted measurement still stands for what's there now.
      if (!scrolled && settled && signature.length > 0) {
        // Changing all the time: measured as it goes, whatever the last report happened to see.
        wanted = [self topChurning] || ![self acceptedMeasurementStands];
        if (!wanted) {
          ++_topSampleReuses;  // back at the top, nothing changed there: the shown look stands, no capture
        }
      }
    } else {
      wanted = YES;
    }
    _themeColor = theme;
    _pageBackgroundColor = bg;
    if (NSColor* canvas = args->GetSize() > 12 ? ParseCSSColor(ToNS(args->GetString(12))) : nil) {
      _canvasColor = canvas;
      _canvasColorDocument = _documentGeneration;
      [self updateHostBackground];
    }
    if (changed) {
      [self notify:DewStateFieldColors];
    }
    if (wanted) {
      [self requestTopSample:0.2];
    } else {
      [self pumpTopSample];
    }
  } else if (name == "dew.framedetached") {
    bool changed = _editableFrames.erase(frameId) > 0;
    if (_mediaFrames.erase(frameId)) {
      [self recomputeMedia];
    }
    if (_mediaSessionFrames.erase(frameId)) {
      [self recomputeMediaSession];
    }
    if (changed) {
      BOOL now = !_editableFrames.empty();
      if (now != _isEditableFocused) {
        _isEditableFocused = now;
        [self notify:DewStateFieldFocus];
      }
    }
  } else if (name == "dew.docpip") {
    _docPiP = YES;
    [self notify:DewStateFieldMedia];
  } else if (name == "dew.docpip.closed") {
    _docPiP = NO;
    [self notify:DewStateFieldMedia];
  } else if (name == "dew.renderviewready") {
    // A new renderer hosts this browser (crash reload / process swap): make sure it has current scripts.
    if (_webContentsView.superview != _container) {
      [self tryReparent];
    }
  } else if (name == "dew.autoresize") {
    // Hosted extension popups size themselves to their content.
    if (args && args->GetSize() >= 2) {
      _autoSize = NSMakeSize(args->GetInt(0), args->GetInt(1));
      [self notify:DewStateFieldPreferredSize];
    }
  }
}

- (void)recomputeMedia {
  bool audible = false, video = false, pip = false, protectedVideo = false;
  for (auto& it : _mediaFrames) {
    audible |= it.second[0];
    video |= it.second[1];
    pip |= it.second[2];
    protectedVideo |= it.second[3];
  }
  DewStateFields f = 0;
  if (_isAudible != audible) {
    _isAudible = audible;
    f |= DewStateFieldAudio;
  }
  const BOOL protectedEnded = _hasProtectedVideo && !protectedVideo;
  if (_hasVideo != video || _isInPictureInPicture != pip || _hasProtectedVideo != protectedVideo) {
    _hasVideo = video;
    _isInPictureInPicture = pip;
    _hasProtectedVideo = protectedVideo;
    f |= DewStateFieldMedia;
  }
  if (f) {
    [self notify:f];
  }
  if (protectedEnded) {
    [self pumpTopSample];  // a measurement held while it was there
  }
}

/// The session reported for the page: of the frames that have one, the one playing (the latest to start when several
/// do), else the one that played last.
- (void)recomputeMediaSession {
  std::string chosen;
  const MediaSessionFrame* best = nullptr;
  for (auto& it : _mediaSessionFrames) {
    const MediaSessionFrame& f = it.second;
    if (!best || (f.playing != best->playing ? f.playing : f.started > best->started)) {
      best = &f;
      chosen = it.first;
    }
  }
  NSString* title = @"";
  NSString* artist = @"";
  NSString* document = @"";
  BOOL playing = NO, next = NO, previous = NO, video = NO;
  if (best) {
    NSData* data = [NSData dataWithBytes:best->json.data() length:best->json.size()];
    NSDictionary* info = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if ([info isKindOfClass:[NSDictionary class]]) {
      playing = [info[@"p"] respondsToSelector:@selector(boolValue)] && [info[@"p"] boolValue];
      next = [info[@"n"] respondsToSelector:@selector(boolValue)] && [info[@"n"] boolValue];
      previous = [info[@"v"] respondsToSelector:@selector(boolValue)] && [info[@"v"] boolValue];
      // A video of the main frame's document: where `-togglePictureInPicture` looks (a frame's video isn't offered).
      CefRefPtr<CefFrame> main = _cefBrowser ? _cefBrowser->GetMainFrame() : nullptr;
      video = [info[@"c"] respondsToSelector:@selector(boolValue)] && [info[@"c"] boolValue] && main &&
              main->GetIdentifier().ToString() == chosen;
      if ([info[@"t"] isKindOfClass:[NSString class]]) {
        title = info[@"t"];
      }
      if ([info[@"a"] isKindOfClass:[NSString class]]) {
        artist = info[@"a"];
      }
      if ([info[@"d"] isKindOfClass:[NSString class]]) {
        document = info[@"d"];
      }
    }
  }
  _mediaSessionDocument = [document copy];
  if (chosen == _mediaSessionFrame && playing == _mediaSessionPlaying && next == _mediaSessionCanGoNext &&
      previous == _mediaSessionCanGoPrevious && video == _mediaSessionHasVideo && [title isEqualToString:_mediaSessionTitle ?: @""] &&
      [artist isEqualToString:_mediaSessionArtist ?: @""]) {
    return;
  }
  _mediaSessionFrame = chosen;
  _mediaSessionPlaying = playing;
  _mediaSessionCanGoNext = next;
  _mediaSessionCanGoPrevious = previous;
  _mediaSessionHasVideo = video;
  _mediaSessionTitle = [title copy];
  _mediaSessionArtist = [artist copy];
  [self notify:DewStateFieldMediaSession];
}

/// The page's frames are gone (crashed, freed in place): no session. The caller notifies.
- (void)clearMediaSession {
  _mediaSessionFrames.clear();
  if (_mediaSessionFrame.empty()) {
    return;
  }
  _mediaSessionFrame.clear();
  _mediaSessionPlaying = _mediaSessionCanGoNext = _mediaSessionCanGoPrevious = _mediaSessionHasVideo = NO;
  _mediaSessionTitle = nil;
  _mediaSessionArtist = nil;
  _mediaSessionDocument = nil;
  [self notify:DewStateFieldMediaSession];
}

- (void)mediaControl:(NSString*)action {
  if (!_cefBrowser || _mediaSessionFrame.empty() || action.length == 0) {
    return;
  }
  CefRefPtr<CefFrame> frame = _cefBrowser->GetFrameByIdentifier(_mediaSessionFrame);
  if (!frame || !frame->IsValid()) {
    return;
  }
  CefRefPtr<CefProcessMessage> msg = CefProcessMessage::Create(DEW_MSG_MEDIA_CONTROL);
  msg->GetArgumentList()->SetString(0, action.UTF8String);
  msg->GetArgumentList()->SetString(1, (_mediaSessionDocument ?: @"").UTF8String);
  frame->SendProcessMessage(PID_RENDERER, msg);
}

// MARK: Page top colour ("Magic" theme)

// Samples the top 4 CSS pixels of the rendered page via CDP Page.captureScreenshot and reports the dominant colour if
// the strip is (nearly) uniform, like WebKit's _sampledPageTopColor (min height 2, max difference 5). Falls back to
// the page's computed background.
// No `clip`: with a clip, Chromium's PageHandler resizes the page's view to clip × scale for the capture
// (RenderWidgetHostView::SetSize — the page saw a W/2 × 2 viewport, relaid out and flickered on every page open and
// tab switch, and our content-fill "corrected" the RWHV frame mid-capture). The whole surface
// is captured instead (fast PNG) and the strip is cropped and analysed off the main thread.
// The page's top colour is the top of the document, measured only once the page has settled
// there: at its top, its scrolling done (the renderer), no wheel / trackpad / momentum input in its window for a moment
// (a fling into the top rubber-bands while the page already reports offset 0), its width and zoom settled, and nothing at
// the top mid-change. A due measurement (`_topSampleWanted`) waits for all of that, through discarded captures too.
// Never while the page has protected video (EME: Widevine on Crunchyroll, Netflix…), playing or paused: a capture is a
// copy request on the page's surface, and for the frame it's taken from (the one on screen) Chromium draws the video into
// the page instead of on its own protected layer, so the video blinks at every capture (seen 2026-11-02: Crunchyroll's
// player flickering; its logo's SVG at the top made the top "dynamic", verified every 5 s). The band keeps its look.
// Scroll input reaching the page: its host window's and, before or around reparenting, Chromium's own (ghost) window's.
- (DewScrollInputState)scrollInput {
  DewScrollInputState host = DewScrollInputForWindow(_hostView.window);
  if (!_ghostNSWindow || _ghostNSWindow == _hostView.window) {
    return host;
  }
  const DewScrollInputState ghost = DewScrollInputForWindow(_ghostNSWindow);
  host.lastInput = MAX(host.lastInput, ghost.lastInput);
  host.gestureActive = host.gestureActive || ghost.gestureActive;
  host.momentumActive = host.momentumActive || ghost.momentumActive;
  host.generation += ghost.generation;
  return host;
}

- (BOOL)topSamplingAllowed {
  return _scrollStateKnown && !_pageScrolledFromTop && _pageScrollSettled &&
         (!_topDirty || DewUptime() - _topDirtyAt > 1.0 || [self topChurning]);
}

// The page's top has been changing without a pause for over a second (an animated header, a ticker): waiting for it to
// be still would never end, so changes there neither hold nor void captures; it is measured at the capture limit (once a
// second) as it goes, each capture a moment old at most. Isolated changes keep the immediate invalidation.
- (BOOL)topChurning {
  const NSTimeInterval now = DewUptime();
  return _lastDirtyAt > 0 && now - _lastDirtyAt < 1.0 && now - _topChurnSince >= 1.0;
}

// The accepted measurement still stands for the page as it is: same signature of what's under its top edge, nothing
// there that can change pixels without changing styles (then and now), same width and zoom, and recent enough.
- (BOOL)acceptedMeasurementStands {
  return _topEdgeSampled && _acceptedSignature && [_acceptedSignature isEqualToString:_topSignature ?: @""] &&
         _acceptedReusable && _topReusable && DewUptime() - _acceptedAt < kTopSampleReuseFor &&
         fabs(_hostView.bounds.size.width - _topEdgeWidth) < 0.5 && fabs(_zoomLevel - _topEdgeZoom) <= 0.0001 &&
         (_hostView.window.backingScaleFactor ?: 1) == _acceptedBacking && _scrollbarGutter == _acceptedGutter;
}

// Asks for a measurement no earlier than `delay` from now (a first frame to paint, a page just shown).
- (void)requestTopSample:(double)delay {
  if (kNoTopSample) {
    return;
  }
  _topSampleWanted = YES;
  _topSampleNotBefore = MAX(_topSampleNotBefore, DewUptime() + delay);
  [self pumpTopSample];
}

- (void)scheduleTopColorSample:(double)delay {
  [self requestTopSample:delay];
}

// Takes the due measurement if everything allows it now; otherwise arms the one deadline at which the time-based
// conditions clear (scrolling, the top's state and the page being shown re-run this when they change).
- (void)pumpTopSample {
  if (kNoTopSample) {
    return;
  }
  if (!_topSampleWanted || _closed || _awaitingDocument || !_active || !_ghostVisible || _topSampleInFlight ||
      ![self topSamplingAllowed]) {
    return;
  }
  if (_hasProtectedVideo) {
    ++_topSampleProtectedHolds;  // still due: taken once the page has no protected video (-recomputeMedia)
    return;
  }
  // The window's shell is sliding (focus mode, the sidebar, split screen, the side panel): a whole-page capture costs the
  // main thread tens of ms in the middle of the slide. Still due: taken when the slide has ended
  // (+setGhostMovesHeld:forWindow:), when the page under the bar is the one the slide arrives at.
  if (_hostView.window && [GhostMovesHeldWindows() containsObject:_hostView.window]) {
    ++_topSampleMotionHolds;  // counts pumps held, not captures: one slide can count several
    return;
  }
  const NSTimeInterval now = DewUptime();
  // One full-surface capture a second; less often amid churn that changes nothing (DewTopSampleBackoff.h).
  const double interval = [self topChurning] ? MAX(1.0, _topChurnInterval) : 1.0;
  NSTimeInterval readyAt = MAX(_topSampleNotBefore, _lastTopSampleTime + interval);
  readyAt = MAX(readyAt, _lastWidthChangeTime + kTopSampleWidthSettle);
  const DewScrollInputState input = [self scrollInput];
  if (input.lastInput > 0) {
    readyAt = MAX(readyAt, input.lastInput + kTopSampleInputSettle);
    if ((input.gestureActive || input.momentumActive) && now - input.lastInput < kTopSampleInputStale) {
      readyAt = MAX(readyAt, now + 0.25);  // fingers on the trackpad or momentum running: look again shortly
    }
    if (readyAt == input.lastInput + kTopSampleInputSettle && readyAt > now) {
      ++_topSampleInputDeferrals;
    }
  }
  if (readyAt > now + 0.001) {
    const NSUInteger pump = ++_topSamplePump;
    __weak DewBrowser* weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((readyAt - now) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      DewBrowser* s = weakSelf;
      if (s && s->_topSamplePump == pump) {
        [s pumpTopSample];
      }
    });
    return;
  }
  _topSampleWanted = NO;
  _topSampleNotBefore = 0;
  [self sampleTopColor];
}

// Verifies the accepted measurement after a while, if the page is still shown at its top (else when it gets back there).
- (void)armTopSampleRefresh {
  const NSUInteger refresh = ++_topSampleRefresh;
  const double after = _acceptedReusable ? kTopSampleReuseFor : kTopSampleDynamicRefresh;
  __weak DewBrowser* weakSelf = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(after * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    DewBrowser* s = weakSelf;
    if (s && s->_topSampleRefresh == refresh && !s->_closed && s->_active && s->_ghostVisible) {
      [s requestTopSample:0];
    }
  });
}

- (void)sampleTopColor {
  [self sampleTopColorFromSurface:YES];
}

- (void)sampleTopColorFromSurface:(BOOL)fromSurface {
  if (kNoTopSample) {
    return;
  }
  if (!_cefBrowser || !_active || !_ghostVisible || _closed || _awaitingDocument || ![self topSamplingAllowed] ||
      _hasProtectedVideo) {
    _topSampleWanted = YES;  // still due: taken when the page is shown / back at its top
    return;
  }
  if (_topSampleInFlight) {
    _topSampleWanted = YES;
    return;
  }
  _topSampleInFlight = YES;  // one screenshot at a time per browser
  ++_topColorSampleCount;
  _lastTopSampleTime = DewUptime();
  const NSUInteger generation = _documentGeneration;
  NSString* params = [NSString stringWithFormat:@"{\"format\":\"png\",\"optimizeForSpeed\":true,\"fromSurface\":%@}",
                                                fromSurface ? @"true" : @"false"];
  NSColorSpace* screenSpace = (_hostView.window.screen ?: NSScreen.mainScreen).colorSpace;
  const CGFloat pageHeight = MAX(1, _hostView.bounds.size.height);
  const CGFloat pageWidth = _hostView.bounds.size.width;
  const CGFloat backing = _hostView.window.backingScaleFactor ?: NSScreen.mainScreen.backingScaleFactor;
  const double zoom = _zoomLevel;
  const double gutter = _scrollbarGutter * pow(1.2, zoom);  // CSS px → points
  const NSUInteger activity = _activityGeneration;
  const BOOL churning = [self topChurning];
  const NSUInteger inputGeneration = [self scrollInput].generation;
  NSString* signature = _topSignature;
  NSString* topKey = _topKey;
  const BOOL loadingAtStart = _isLoading;
  const BOOL reusable = _topReusable;
  NSURL* pageURL = [self committedMainFrameURL];
  __weak DewBrowser* weakSelf = self;
  [self executeDevToolsMethod:@"Page.captureScreenshot"
                   paramsJSON:params
                   completion:^(NSString* json, NSString* error) {
                     DewBrowser* s = weakSelf;
                     if (!s) {
                       return;
                     }
                     if (!json) {
                       [s finishTopColorSample];
                       if (s->_documentGeneration == generation) {
                         [s topSampleFailed];
                       }
                       return;
                     }
                     dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                       NSColor* c = nil;
                       DewTopEdge* edge = nil;
                       double measureMicros = 0;
                       size_t surfaceWidth = 0;
                       NSData* picture = nil;
                       double pictureMicros = 0;
                       const CFAbsoluteTime started = CFAbsoluteTimeGetCurrent();
                       const BOOL decoded = [DewBrowser topStripFromScreenshotJSON:json
                                                                        pageWidth:pageWidth
                                                                       pageHeight:pageHeight
                                                                          gutter:gutter
                                                                      screenSpace:screenSpace
                                                                            color:&c
                                                                             edge:&edge
                                                                     surfaceWidth:&surfaceWidth
                                                                    measureMicros:&measureMicros
                                                                          picture:&picture
                                                                    pictureMicros:&pictureMicros];
                       const double micros = (CFAbsoluteTimeGetCurrent() - started) * 1e6 - pictureMicros;
                       dispatch_async(dispatch_get_main_queue(), ^{
                         DewBrowser* s2 = weakSelf;
                         if (!s2) {
                           return;
                         }
                         s2->_topStripAnalysisMicros += micros;
                         s2->_topEdgeMeasureMicros += measureMicros;
                         s2->_pagePictureMicros += pictureMicros;
                         if (s2->_closed || s2->_documentGeneration != generation) {
                           [s2 finishTopColorSample];
                           return;  // an old document's
                         }
                         if (!decoded) {
                           [s2 finishTopColorSample];
                           [s2 topSampleFailed];  // not painted yet, or unreadable
                           return;
                         }
                         // Painted: the page's last picture (nothing else reads it; a page that crashes shows it).
                         if (picture) {
                           s2->_lastPictureData = picture;
                           s2->_lastPictureURL = pageURL;
                           ++s2->_pagePictureCount;
                         }
                         s2->_topSampleFailures = 0;
                         // Moved (scrolled, a rubber-band, the top changing, a resize) since the capture began: it may
                         // not show the page's settled top. Keep what's shown; measure again once settled.
                         if (![s2 topSampleStillValid:activity input:inputGeneration]) {
                           ++s2->_topSampleScrollDiscards;
                           [s2 finishTopColorSample];
                           [s2 requestTopSample:0];
                           return;
                         }
                         dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kTopSampleScrollGrace * NSEC_PER_SEC)),
                                        dispatch_get_main_queue(), ^{
                                          DewBrowser* s3 = weakSelf;
                                          if (!s3) {
                                            return;
                                          }
                                          // The capture stays in flight until this decision (no other one starts).
                                          [s3 finishTopColorSampleQuietly];
                                          if (s3->_closed || s3->_documentGeneration != generation) {
                                            [s3 pumpTopSample];
                                            return;
                                          }
                                          if (![s3 topSampleStillValid:activity input:inputGeneration]) {
                                            ++s3->_topSampleScrollDiscards;
                                            [s3 requestTopSample:0];
                                            return;
                                          }
                                          // A same-document navigation meanwhile: the capture's page is unknown.
                                          NSURL* now = [s3 committedMainFrameURL];
                                          // A capture amid changes may not show what its signature describes: never
                                          // reused (and verified once the changes stop).
                                          const BOOL settledCapture = !churning && ![s3 topChurning] &&
                                                                      [signature ?: @"" isEqualToString:s3->_topSignature ?: @""];
                                          [s3 publishTopColor:c
                                                         edge:edge
                                                    signature:signature
                                                       topKey:topKey
                                               loadingAtStart:loadingAtStart
                                                     reusable:reusable && settledCapture
                                                      pageURL:[now isEqual:pageURL] ? pageURL : nil
                                                    pageWidth:pageWidth
                                                         zoom:zoom
                                                      backing:backing
                                                 surfaceWidth:surfaceWidth];
                                          [s3 pumpTopSample];
                                        });
                       });
                     });
                   }];
}

// A capture of the page at its top, as it is now laid out: Magic's sample (from any such capture, as before), and the
// band's measurement only when the capture lines up with the page now (width, zoom, surface).
// A capture failed (no screenshot, or nothing painted yet): keep what's shown and try again, a few times; after that,
// the periodic verification of an accepted measurement tries later still (a dynamic top must not go stale for good).
- (void)topSampleFailed {
  if (++_topSampleFailures <= 3) {
    [self requestTopSample:0.5];
  } else if (_acceptedSignature) {
    _topSampleFailures = 0;
    [self armTopSampleRefresh];
  }
}

// No movement since a capture began (activity in the page, input in its window) and the page still settled at its top.
- (BOOL)topSampleStillValid:(NSUInteger)activity input:(NSUInteger)inputGeneration {
  return _activityGeneration == activity && [self scrollInput].generation == inputGeneration &&
         [self topSamplingAllowed];
}

- (void)publishTopColor:(NSColor*)c
                   edge:(DewTopEdge*)edge
              signature:(NSString*)signature
                 topKey:(NSString*)topKey
         loadingAtStart:(BOOL)loadingAtStart
               reusable:(BOOL)reusable
                pageURL:(NSURL*)pageURL
              pageWidth:(CGFloat)pageWidth
                   zoom:(double)zoom
                backing:(CGFloat)backing
           surfaceWidth:(size_t)surfaceWidth {
  BOOL changed = NO;
  // What the backoff counts as a change: as `changed`, but a nil colour (a nonuniform strip) again is no change.
  BOOL shownChanged = !(c == _pageTopColor || [c isEqual:_pageTopColor]);
  BOOL accepted = NO;  // the band's measurement taken from this capture (not discarded for its geometry)
  if (![c isEqual:_pageTopColor]) {  // Magic's sample: as before, from any capture (at the page's top)
    _pageTopColor = c;
    changed = YES;
  }
  _lastTopSampleSurfaceWidth = (double)surfaceWidth;
  _lastTopSampleExpectedWidth = pageWidth * backing;
  // The band's measurement only from a capture of the page as it is now laid out: not one resized or zoomed during the
  // capture, nor a surface that hasn't caught up with the view (its columns wouldn't line up with the band). Measure
  // again, a bounded number of times.
  if (fabs(_hostView.bounds.size.width - pageWidth) >= 0.5 || fabs(_zoomLevel - zoom) > 0.0001 ||
      fabs((double)surfaceWidth - pageWidth * backing) > 2 * backing) {
    ++_topSampleGeometryDiscards;
    if (_topSampleGeometryRetries++ < 2) {
      [self scheduleTopColorSample:kTopSampleWidthSettle];
    }
  } else {
    accepted = YES;
    _topSampleGeometryRetries = 0;
    _topEdgeWidth = pageWidth;
    _topEdgeZoom = zoom;
    ++_topEdgeSampleSerial;
    // The accepted baseline: what was under the top edge when this capture began, promoted with its look.
    _acceptedSignature = signature;
    _acceptedTopKey = topKey;
    // Only the window's default background under the bar in a capture begun while the page was loading (it cleared its
    // own and hasn't painted yet): the band keeps its look until a capture begun once loaded (one is requested when
    // loading ends).
    const BOOL provisional = [topKey isEqualToString:@"~"] && loadingAtStart;
    if (provisional != _topEdgeProvisional) {
      _topEdgeProvisional = provisional;
      changed = shownChanged = YES;
    }
    if (provisional && !_isLoading) {
      [self requestTopSample:0.25];  // loading ended while it was taken: replaced by one taken now
    }
    _acceptedReusable = reusable && signature.length > 0;
    _acceptedAt = DewUptime();
    _acceptedBacking = backing;
    _acceptedGutter = _scrollbarGutter;
    [self armTopSampleRefresh];
    _topEdgeSampleTopColor = _pageTopColor;
    _topEdgeSampleThemeColor = _themeColor;
    _topEdgeSampleBackgroundColor = _pageBackgroundDefault ? nil : _pageBackgroundColor;
    // Announced with the next change only: a capture confirming what's shown changes nothing for the app.
    if (!_topEdgeSampled) {
      _topEdgeSampled = YES;
      changed = shownChanged = YES;
    }
    if (edge != _topEdge && ![edge isEqual:_topEdge]) {
      _topEdge = edge;
      changed = shownChanged = YES;
    }
    if (pageURL != _topEdgePageURL && ![pageURL isEqual:_topEdgePageURL]) {
      _topEdgePageURL = pageURL;
      changed = shownChanged = YES;
    }
  }
  const double interval = dew::NextTopChurnInterval(_topChurnInterval, accepted, shownChanged, [self topChurning]);
  if (interval > MAX(1.0, _topChurnInterval) && ++_topSampleBackoffs == 1) {
    Log("top sample: browser %ld backs off amid a busy top", (long)self.cefIdentifier);  // once a browser
  }
  _topChurnInterval = interval;
  if (changed) {
    [self notify:DewStateFieldColors];
  }
}

// The main frame's committed URL, same-document navigations (pushState) included.
- (NSURL*)committedMainFrameURL {
  CefRefPtr<CefFrame> main = _cefBrowser ? _cefBrowser->GetMainFrame() : nullptr;
  return main ? ToURL(main->GetURL()) : nil;
}

- (void)finishTopColorSample {
  _topSampleInFlight = NO;
  [self pumpTopSample];
}

- (void)finishTopColorSampleQuietly {
  _topSampleInFlight = NO;
}

// Background queue: decodes a full-surface CDP screenshot, returns the dominant colour of its top 4 CSS pixels and the same
// strip measured column by column for the toolbar band (`DewMeasureTopEdge`). Returns NO for failed or unpainted
// captures. YES + nil colour is a painted, nonuniform strip: clear the old sample.
+ (BOOL)topStripFromScreenshotJSON:(NSString*)json
                         pageWidth:(CGFloat)pageWidth
                        pageHeight:(CGFloat)pageHeight
                            gutter:(double)gutter  // points
                       screenSpace:(NSColorSpace*)screenSpace
                             color:(NSColor**)color
                              edge:(DewTopEdge**)edge
                      surfaceWidth:(size_t*)surfaceWidth
                     measureMicros:(double*)measureMicros
                           picture:(NSData**)picture
                     pictureMicros:(double*)pictureMicros {
  *color = nil;
  *edge = nil;
  *surfaceWidth = 0;
  *measureMicros = 0;
  *picture = nil;
  *pictureMicros = 0;
  NSDictionary* d = [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
  NSData* png = [[NSData alloc] initWithBase64EncodedString:d[@"data"] ?: @"" options:0];
  if (!png.length) {
    return NO;
  }
  CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)png, nullptr);
  CGImageRef full = src ? CGImageSourceCreateImageAtIndex(src, 0, nullptr) : nullptr;
  if (src) {
    CFRelease(src);
  }
  if (!full) {
    return NO;
  }
  const size_t w = CGImageGetWidth(full), h = CGImageGetHeight(full);
  *surfaceWidth = w;
  const size_t rows = MAX((size_t)2, (size_t)ceil(4.0 * (double)h / pageHeight));  // 4 CSS px at the surface's scale
  CGImageRef strip = CGImageCreateWithImageInRect(full, CGRectMake(0, 0, w, MIN(rows, h)));
  const CFAbsoluteTime pictureStarted = CFAbsoluteTimeGetCurrent();
  // DEW_ENGINE_NO_PAGE_PICTURE (measurement only): the top-colour capture runs, the crash card's picture isn't rebuilt.
  static const bool noPagePicture = getenv("DEW_ENGINE_NO_PAGE_PICTURE") != nullptr;
  *picture = noPagePicture ? nil : [DewBrowser pagePictureFrom:full screenSpace:screenSpace];
  *pictureMicros = (CFAbsoluteTimeGetCurrent() - pictureStarted) * 1e6;
  CGImageRelease(full);
  if (!strip) {
    return NO;
  }
  NSBitmapImageRep* rep = [DewBrowser sRGBStrip:[[NSBitmapImageRep alloc] initWithCGImage:strip] screenSpace:screenSpace];
  CGImageRelease(strip);
  if (!rep || rep.pixelsWide == 0 || rep.pixelsHigh == 0) {
    return NO;
  }
  // One read of the strip, shared by both analyses.
  const size_t sw = (size_t)rep.pixelsWide, sh = (size_t)rep.pixelsHigh;
  std::vector<uint8_t> rgba(sw * sh * 4);
  const BOOL hasAlpha = rep.hasAlpha;
  for (size_t y = 0; y < sh; ++y) {
    for (size_t x = 0; x < sw; ++x) {
      NSUInteger p[4] = {0, 0, 0, 255};
      [rep getPixel:p atX:(NSInteger)x y:(NSInteger)y];
      uint8_t* o = &rgba[(y * sw + x) * 4];
      o[0] = (uint8_t)MIN(p[0], 255u);
      o[1] = (uint8_t)MIN(p[1], 255u);
      o[2] = (uint8_t)MIN(p[2], 255u);
      o[3] = hasAlpha ? (uint8_t)MIN(p[3], 255u) : 255;
    }
  }
  BOOL painted = NO;
  *color = [DewBrowser dominantColorIn:rgba.data() width:sw height:sh painted:&painted];
  if (painted) {
    const CFAbsoluteTime started = CFAbsoluteTimeGetCurrent();
    const size_t gutterPx = pageWidth > 0 ? (size_t)llround(fabs(gutter) * (double)sw / pageWidth) : 0;
    *edge = DewMeasureTopEdge(rgba.data(), sw, sh, gutter < 0 ? gutterPx : 0, gutter > 0 ? gutterPx : 0,
                             pageWidth > 0 ? (double)sw / pageWidth : 1);
    *measureMicros = (CFAbsoluteTimeGetCurrent() - started) * 1e6;
  }
  return painted;
}

// The page's last picture from a capture: 256 px wide at most, a JPEG of a few kB. It's only ever shown behind frost (a
// crashed page's card), where finer detail can't be seen; kept compressed so a page costs next to no memory for it.
// The capture is untagged in the screen's space (`sRGBStrip:`): tagged so, drawn into sRGB.
+ (NSData*)pagePictureFrom:(CGImageRef)full screenSpace:(NSColorSpace*)screenSpace {
  const size_t w = CGImageGetWidth(full), h = CGImageGetHeight(full);
  if (w == 0 || h == 0) {
    return nil;
  }
  const double scale = MIN(1.0, 256.0 / (double)w);
  const size_t pw = MAX((size_t)1, (size_t)llround((double)w * scale)), ph = MAX((size_t)1, (size_t)llround((double)h * scale));
  CGImageRef source = full;
  CGImageRef tagged = nullptr;
  if (screenSpace.CGColorSpace && CGColorSpaceGetNumberOfComponents(screenSpace.CGColorSpace) == 3) {
    tagged = CGImageCreateCopyWithColorSpace(full, screenSpace.CGColorSpace);
    if (tagged) {
      source = tagged;
    }
  }
  CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGContextRef ctx = CGBitmapContextCreate(nullptr, pw, ph, 8, 0, srgb, kCGImageAlphaNoneSkipLast);
  CGColorSpaceRelease(srgb);
  NSMutableData* data = nil;
  if (ctx) {
    CGContextSetInterpolationQuality(ctx, kCGInterpolationMedium);
    CGContextDrawImage(ctx, CGRectMake(0, 0, (CGFloat)pw, (CGFloat)ph), source);
    if (CGImageRef small = CGBitmapContextCreateImage(ctx)) {
      data = [NSMutableData data];
      CGImageDestinationRef dest = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)data, CFSTR("public.jpeg"), 1, nullptr);
      if (dest) {
        NSDictionary* options = @{(__bridge NSString*)kCGImageDestinationLossyCompressionQuality : @0.6};
        CGImageDestinationAddImage(dest, small, (__bridge CFDictionaryRef)options);
        if (!CGImageDestinationFinalize(dest)) {
          data = nil;
        }
        CFRelease(dest);
      } else {
        data = nil;
      }
      CGImageRelease(small);
    }
    CGContextRelease(ctx);
  }
  if (tagged) {
    CGImageRelease(tagged);
  }
  return data.length ? data : nil;
}

// Renderers Dew ended for a stuck page (pid → when): every page in one hears `ended-stuck`, not a crash. Kept a
// minute (the termination is reported within moments).
static NSMutableDictionary<NSNumber*, NSNumber*>* EndedOnPurpose() {
  static NSMutableDictionary<NSNumber*, NSNumber*>* ended = [NSMutableDictionary dictionary];
  return ended;
}

static void DewNoteRendererEndedOnPurpose(int pid) {
  NSMutableDictionary<NSNumber*, NSNumber*>* ended = EndedOnPurpose();
  const NSTimeInterval now = DewUptime();
  for (NSNumber* key in ended.allKeys) {
    if (now - ended[key].doubleValue > 60) {
      [ended removeObjectForKey:key];
    }
  }
  ended[@(pid)] = @(now);
}

static BOOL DewRendererEndedOnPurpose(int pid) {
  NSNumber* at = EndedOnPurpose()[@(pid)];
  return at && DewUptime() - at.doubleValue <= 60;
}

static BOOL DewRendererEndedRecently(NSTimeInterval seconds) {
  const NSTimeInterval now = DewUptime();
  for (NSNumber* at in EndedOnPurpose().allValues) {
    if (now - at.doubleValue <= seconds) {
      return YES;
    }
  }
  return NO;
}

void DewNotePersonInput(NSEvent* event) {
  NSView* content = event.window.contentView;
  if (!content) {
    return;
  }
  // A page in one of Dew's marked layers over the content view (HitOverContentView) is what the click reached, not the
  // page under it; anywhere else the content view answers, as before (AppKit's title bar never takes the credit).
  NSView* hit = HitOverContentView(event.window, event.locationInWindow)
      ?: [content hitTest:[content.superview convertPoint:event.locationInWindow fromView:nil]];
  for (NSView* v = hit; v; v = v.superview) {
    if ([v isKindOfClass:DewHostView.class]) {
      [((DewHostView*)v).owner notePersonInput];
      return;
    }
  }
}

// The person focused an editable field in this page, or types in one: the extensions with content scripts in it hold
// their priority lease (patch 0016), so a password manager's worker answers its field at once on a busy Mac. While
// typing, at most once a second (a lease lasts at least as long). A focus without a click or key in the last 5 s (as a
// page's transient activation) leases once a document (a field autofocused at load): a page's script moving focus
// around doesn't keep extensions boosted.
- (void)leaseExtensionsTyping:(BOOL)typing {
  const auto lease = dew::ExtensionLease().lease;
  if (!lease || !_cefBrowser || _closed) {
    return;
  }
  const NSTimeInterval now = DewUptime();
  if (typing && now - _extensionLeaseTypedAt < 1.0) {
    return;
  }
  if (!typing && now - _personInputAt > 5.0) {
    if (_scriptedFocusLeaseDocument == _documentGeneration + 1) {
      return;
    }
    _scriptedFocusLeaseDocument = _documentGeneration + 1;
  }
  _extensionLeaseTypedAt = now;
  lease(_cefBrowser->GetIdentifier());
}

- (NSData*)lastPictureData {
  return _lastPictureData;
}

- (NSURL*)lastPictureURL {
  return _lastPictureURL;
}

// MARK: Not responding

static const NSTimeInterval kUnresponsiveDelay = 15;  // Chromium's hang delay (kHungRendererDelay)

// A person clicked the shown page or pressed a key for it (mouse and key, down and up, after the page was sent it): its
// main frame is asked to answer, unless a question is already out (one at a time, as for Chromium's hang monitor).
// Asked a moment later, so the question queues behind the input: a click whose own handler sticks (`click` runs on
// mouse-up) is answered only once that handler ends.
- (void)notePersonInput {
  _personInputAt = DewUptime();
  if (_closed || !_cefBrowser || _isCrashed || _discarded || !_active || !_ghostVisible || _pendingJSDialog) {
    return;
  }
  if (_pingID) {
    // The answer to the question out may already be on its way, from before this input reached the page: asked again
    // once it's back, so the newest input is always watched (`pingAnswered:`).
    _inputSincePing = YES;
    return;
  }
  if (_pingScheduled) {
    return;  // the question goes out after this input anyway
  }
  _pingScheduled = YES;
  __weak DewBrowser* weakSelf = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.1 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    DewBrowser* s = weakSelf;
    if (s) {
      s->_pingScheduled = NO;
      [s askPageToAnswer];
    }
  });
}

- (void)testAcceptChromeDialogWithin:(NSTimeInterval)budget {
  [self acceptChromeDialogWithin:budget];
}

- (void)testAskPageToAnswer {
  [self askPageToAnswer];
}

- (void)askPageToAnswer {
  if (_pingID || _closed || !_cefBrowser || _isCrashed || _discarded || !_active || !_ghostVisible || _pendingJSDialog) {
    return;
  }
  CefRefPtr<CefFrame> main = _cefBrowser->GetMainFrame();
  if (!main || !main->IsValid()) {
    return;
  }
  static int nextPing = 0;
  _pingID = ++nextPing;
  CefRefPtr<CefProcessMessage> msg = CefProcessMessage::Create(DEW_MSG_PING);
  msg->GetArgumentList()->SetInt(0, _pingID);
  main->SendProcessMessage(PID_RENDERER, msg);
  [self armPingDeadline];
}

- (void)armPingDeadline {
  const NSUInteger deadline = ++_pingDeadline;
  __weak DewBrowser* weakSelf = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kUnresponsiveDelay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    DewBrowser* s = weakSelf;
    if (s && s->_pingDeadline == deadline && s->_pingID) {
      [s pingUnanswered];
    }
  });
}

// No answer in time. Not when Dew itself has the page waiting (a JS dialog, a modal window or a sheet over its
// window: the renderer can be waiting for those, e.g. a print dialog), or while its DevTools window is open (it may be
// paused in the debugger): then the question is called off.
- (void)pingUnanswered {
  if (!_active) {
    return;  // hidden: watched again once shown (-setVisible:)
  }
  if (!_ghostVisible) {
    [self armPingDeadline];  // its window is out of sight (minimised): looked at again later
    return;
  }
  NSWindow* window = _hostView.window;
  if (_closed || _isCrashed || [self rendererWaitsForADialog] || NSApp.modalWindow || window.attachedSheet ||
      (_cefBrowser && _cefBrowser->GetHost()->HasDevTools())) {
    [self callOffPing];
    return;
  }
  [self reportUnresponsive];
}

// A JS dialog keeps its renderer waiting for the person: this page's, or another page's in the same renderer (one main
// thread for all of them, e.g. a page and the one it opened). Not knowing either pid, another page's dialog counts too:
// better no card than a false one.
- (BOOL)rendererWaitsForADialog {
  if (_pendingJSDialog) {
    return YES;
  }
  const int pid = [self currentMainRendererPID];
  for (DewBrowser* b in LiveBrowsers()) {
    if (b == self || !b->_pendingJSDialog) {
      continue;
    }
    const int other = [b currentMainRendererPID];
    if (!pid || !other || other == pid) {
      return YES;
    }
  }
  return NO;
}

// Says the page is stuck, unless a report is already waiting for the app's answer (both watches can report).
- (void)reportUnresponsive {
  if (_awaitingHangAnswer || _closed) {
    return;
  }
  _awaitingHangAnswer = YES;
  _toldUnresponsive = YES;
  ++_unresponsiveReports;
  Log("browser %ld: not responding (report %lu)", (long)_handleIdentifier, (unsigned long)_unresponsiveReports);
  __weak DewBrowser* weakSelf = self;
  DewUnresponsiveRequest* request = [[DewUnresponsiveRequest alloc]
      initWithWait:^{
        [weakSelf keepWaitingForStuckPage];
      }
      terminate:^{
        [weakSelf endStuckRenderer];
      }];
  [self.delegate browser:self becameUnresponsive:request];
}

// Wait: still unanswered after another kUnresponsiveDelay, it's reported again.
- (void)keepWaitingForStuckPage {
  _awaitingHangAnswer = NO;
  if (_cefHangCallback) {
    CefRefPtr<CefUnresponsiveProcessCallback> callback = _cefHangCallback;
    _cefHangCallback = nullptr;
    callback->Wait();
  }
  if (_pingID && !_closed) {
    [self armPingDeadline];
  }
}

// Reload: the stuck renderer is ended (`renderProcessTerminated` follows; pages sharing it go with it): through
// Chromium's own callback when it reported, else by its pid (only a child process of this app). Unknown: nothing
// ends, and the app recreates the page.
- (void)endStuckRenderer {
  _awaitingHangAnswer = NO;
  // The renderer of the main frame there is now, never one a navigation left behind.
  const int pid = [self currentMainRendererPID];
  if (_cefHangCallback) {
    CefRefPtr<CefUnresponsiveProcessCallback> callback = _cefHangCallback;
    _cefHangCallback = nullptr;
    if (pid) {
      DewNoteRendererEndedOnPurpose(pid);
    }
    callback->Terminate();
    return;
  }
  struct proc_bsdinfo info = {};
  if (pid <= 1 || pid == getpid() ||
      proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof(info)) != (int)sizeof(info) || (int)info.pbi_ppid != getpid()) {
    Log("browser %ld: stuck renderer unknown (pid %d): not ended", (long)_handleIdentifier, pid);
    return;
  }
  Log("browser %ld: ending its stuck renderer (pid %d)", (long)_handleIdentifier, pid);
  DewNoteRendererEndedOnPurpose(pid);
  kill(pid, SIGKILL);
}

// The main frame's renderer pid, tied to that frame: a navigation into another renderer replaces the main frame (a
// new identifier), and a pid learned from the old one no longer counts.
- (void)learnMainRendererPID:(int)pid frame:(CefRefPtr<CefFrame>)frame {
  if (pid > 1 && frame) {
    _mainRendererPID = pid;
    _mainRendererFrame = frame->GetIdentifier().ToString();
  }
}

// The main frame's renderer pid when no answer has told it yet (a page another page opened can commit and load before
// this browser hears of it): asked at a main-frame load end and when the page is shown. The answer is a ping's, with an
// id no question has (-1).
- (void)askMainRendererPIDIfUnknown {
  if (_closed || !_cefBrowser || _isCrashed || _discarded || [self currentMainRendererPID]) {
    return;
  }
  CefRefPtr<CefFrame> main = _cefBrowser->GetMainFrame();
  if (!main || !main->IsValid()) {
    return;
  }
  CefRefPtr<CefProcessMessage> msg = CefProcessMessage::Create(DEW_MSG_PING);
  msg->GetArgumentList()->SetInt(0, -1);
  main->SendProcessMessage(PID_RENDERER, msg);
}

- (int)currentMainRendererPID {
  CefRefPtr<CefFrame> main = _cefBrowser ? _cefBrowser->GetMainFrame() : nullptr;
  if (_mainRendererPID <= 1 || !main || main->GetIdentifier().ToString() != _mainRendererFrame) {
    return 0;
  }
  return _mainRendererPID;
}

- (void)pingAnswered:(int)ping {
  if (ping != _pingID) {
    return;
  }
  const BOOL followUp = _inputSincePing;
  [self callOffPing];
  if (followUp) {
    // Input since then: asked again the way input is (a moment later: input and questions take separate ways to the
    // page, so the question must not overtake it).
    [self notePersonInput];
  }
}

// The question is answered, or no answer is coming (hidden, another document, a dialog): a page reported stuck isn't
// any more.
- (void)callOffPing {
  _pingID = 0;
  _inputSincePing = NO;
  ++_pingDeadline;
  _awaitingHangAnswer = NO;
  _cefHangCallback = nullptr;
  if (_toldUnresponsive) {
    _toldUnresponsive = NO;
    if (!_closed) {
      [self.delegate browserBecameResponsive:self];
    }
  }
}

// Chromium's hang monitor, when it reports (a page without a DevTools session): the same report, and its callback
// ends the renderer on Reload.
- (void)onRenderProcessUnresponsive:(CefRefPtr<CefUnresponsiveProcessCallback>)callback {
  if (_closed) {
    return;  // nobody to ask: it keeps waiting
  }
  _cefHangCallback = callback;
  [self reportUnresponsive];
}

- (void)onRenderProcessResponsive {
  if (!_active) {
    _cefHangCallback = nullptr;  // Chromium stops watching a hidden page and says so: not an answer
    return;
  }
  [self callOffPing];
}

// CDP surface screenshots hold the display's colour space (Display P3 here) but the PNG is untagged: #ffcc00 read raw as
// (249, 207, 69). Tag it with the screen's space, then sample in sRGB (CSS colours / Dew themes).
+ (NSBitmapImageRep*)sRGBStrip:(NSBitmapImageRep*)rep screenSpace:(NSColorSpace*)screenSpace {
  if (!rep || rep.pixelsWide == 0 || rep.pixelsHigh == 0) {
    return nil;
  }
  if (screenSpace && ![screenSpace isEqual:NSColorSpace.sRGBColorSpace]) {
    if (NSBitmapImageRep* tagged = [rep bitmapImageRepByRetaggingWithColorSpace:screenSpace]) {
      rep = tagged;
    }
  }
  if (rep.colorSpace && ![rep.colorSpace isEqual:NSColorSpace.sRGBColorSpace]) {
    NSBitmapImageRep* srgb = [rep bitmapImageRepByConvertingToColorSpace:NSColorSpace.sRGBColorSpace
                                                         renderingIntent:NSColorRenderingIntentDefault];
    if (srgb) {
      rep = srgb;
    }
  }
  return rep;
}

// The Magic theme's sampled top (unchanged algorithm): the colour of a 6-wide RGB bin holding ≥60% of the strip.
+ (NSColor*)dominantColorIn:(const uint8_t*)rgba width:(size_t)width height:(size_t)height painted:(BOOL*)painted {
  *painted = NO;
  std::map<uint32_t, int> hist;
  int total = 0;
  int opaque = 0;
  for (size_t i = 0; i < width * height; ++i) {
    const uint8_t* p = rgba + i * 4;
    if (p[3] < 128) {
      total++;  // not painted yet: counts against dominance, never as a colour
      continue;
    }
    // Quantise to 5-level tolerance like WebKit's "max difference 5".
    uint32_t key = ((uint32_t)(p[0] / 6) << 16) | ((uint32_t)(p[1] / 6) << 8) | (uint32_t)(p[2] / 6);
    hist[key]++;
    opaque++;
    total++;
  }
  *painted = total > 0 && opaque >= total * 0.9;
  if (!*painted) {
    return nil;
  }
  uint32_t best = 0;
  int bestCount = 0;
  for (auto& it : hist) {
    if (it.second > bestCount) {
      bestCount = it.second;
      best = it.first;
    }
  }
  if (total == 0 || bestCount < total * 0.6) {
    return nil;
  }
  double r = ((best >> 16) & 0xff) * 6 + 3, g = ((best >> 8) & 0xff) * 6 + 3, b = (best & 0xff) * 6 + 3;
  return [NSColor colorWithSRGBRed:MIN(r, 255) / 255.0 green:MIN(g, 255) / 255.0 blue:MIN(b, 255) / 255.0 alpha:1];
}

// MARK: Popups

- (DewOpenDecision)onBeforePopupURL:(NSURL*)url
                       disposition:(DewDisposition)disposition
                          features:(DewPopupFeatures*)features
                       userGesture:(BOOL)gesture
                           popupId:(int)popupId
                            client:(CefRefPtr<CefClient>&)client
                         extraInfo:(CefRefPtr<CefDictionaryValue>&)extraInfo {
  id<DewBrowserDelegate> delegate = self.delegate;
  DewOpenDecision decision = delegate ? [delegate browser:self willOpenURL:url disposition:disposition features:features userGesture:gesture]
                                     : DewOpenDecisionBlock;
  if (decision != DewOpenDecisionAllow) {
    return decision;
  }
  DewEngineCore* engine = _engine;
  DewBrowser* child = [[DewBrowser alloc] initWithEngine:engine
                                           profileKind:_profileKind
                                             profileID:_profileIdentifier
                                        requestContext:_requestContext
                                       backgroundColor:_backgroundColor
                                                active:YES
                                              internal:_internal];
  child.opener = self;
  child->_url = url;
  [engine registerBrowser:child];
  client = child.client;
  extraInfo = [engine makeExtraInfo];
  _pendingPopups[popupId] = PendingPopup{child, disposition, features};
  return DewOpenDecisionAllow;
}

- (void)onBeforePopupAborted:(int)popupId {
  auto it = _pendingPopups.find(popupId);
  if (it == _pendingPopups.end()) {
    return;
  }
  DewBrowser* child = it->second.child;
  _pendingPopups.erase(it);
  [_engine unregisterBrowser:child];
}

- (BOOL)onPopupBrowserViewCreated:(CefRefPtr<CefBrowserView>)popupView isDevTools:(BOOL)devtools {
  return NO;
}

- (CefRefPtr<CefBrowserViewDelegate>)delegateForPopupWithClient:(CefRefPtr<CefClient>)client isDevTools:(BOOL)devtools {
  return nullptr;
}

- (BOOL)onOpenURLFromTab:(NSURL*)url disposition:(DewDisposition)disposition userGesture:(BOOL)gesture {
  DewPopupFeatures* features = [DewPopupFeatures new];
  id<DewBrowserDelegate> delegate = self.delegate;
  DewOpenDecision decision = delegate ? [delegate browser:self willOpenURL:url disposition:disposition features:features userGesture:gesture]
                                     : DewOpenDecisionBlock;
  if (decision != DewOpenDecisionAllow || !url) {
    return YES;
  }
  DewEngineCore* engine = _engine;
  DewBrowser* child = [[DewBrowser alloc] initWithEngine:engine
                                           profileKind:_profileKind
                                             profileID:_profileIdentifier
                                        requestContext:_requestContext
                                       backgroundColor:_backgroundColor
                                                active:disposition != DewDispositionNewBackgroundTab
                                              internal:_internal];
  child.opener = self;
  [engine registerBrowser:child];
  [child createWithURL:url extraInfo:[engine makeExtraInfo]];
  __weak DewBrowser* weakSelf = self;
  dispatch_async(dispatch_get_main_queue(), ^{
    DewBrowser* s = weakSelf;
    if (s && !child.isClosed) {
      [s.delegate browser:s didOpenChild:child disposition:disposition features:features];
    }
  });
  return YES;
}

// MARK: Keyboard, dialogs, permissions, menus

- (BOOL)onKeyEvent:(NSEvent*)event pre:(BOOL)pre {
  // A key sent through DevTools (`dew key`) is for this page alone, but Chromium builds it an NSEvent with no window, and
  // it would run the app's shortcuts for whichever page has the keyboard (⌘W closing that page) whenever the app is
  // active. Before the page: it goes on to the page. After: taken, or Chromium would offer it to the main menu.
  if (event.window == nil && event.windowNumber == 0) {
    return !pre;
  }
  id<DewBrowserDelegate> d = self.delegate;
  return d ? [d browser:self handleKeyEvent:event preDispatch:pre] : NO;
}

- (BOOL)onChromeCommand:(int)commandId {
  // Chrome accelerators/menu commands never run on their own: Dew owns every shortcut.
  return NO;
}

- (BOOL)onJSDialog:(DewJSDialogRequest*)request {
  id<DewBrowserDelegate> d = self.delegate;
  if (!d) {
    return NO;
  }
  BOOL handled = [d browser:self requestsJSDialog:request];
  if (handled) {
    _pendingJSDialog = request;
    [self callOffPing];  // the page waits for the person now, not stuck
  }
  return handled;
}

- (void)cancelPendingJSDialog {
  DewJSDialogRequest* request = _pendingJSDialog;
  _pendingJSDialog = nil;
  [request dismissFromEngine];
}

- (void)onPermissionRequest:(DewPermissionRequest*)request {
  id<DewBrowserDelegate> d = self.delegate;
  if (!d) {
    [request respondWithDecision:DewPermissionDecisionDeny remember:NO];
    return;
  }
  [_pendingPermissions addObject:request];
  if (_pendingPermissions.count > 20) {
    [_pendingPermissions removeObjectAtIndex:0];
  }
  [d browser:self requestsPermission:request];
}

- (void)onDismissPermissionPrompt:(uint64_t)promptId {
  for (DewPermissionRequest* r in [_pendingPermissions copy]) {
    if (!r.isMediaRequest && r.promptId == promptId) {
      [r dismissFromEngine];
      [_pendingPermissions removeObject:r];
    }
  }
}

- (NSArray<DewContextMenuAction*>*)contextActionsFor:(DewContextMenuContext*)context {
  id<DewBrowserDelegate> d = self.delegate;
  return d ? [d browser:self contextMenuActionsForContext:context] : @[];
}

- (void)contextActionSelected:(NSString*)identifier context:(DewContextMenuContext*)context {
  [self.delegate browser:self didSelectContextMenuAction:identifier context:context];
}

// MARK: DevTools protocol (per page)

- (void)registerDevToolsObserver {
  if (_devToolsRegistration || !_cefBrowser) {
    return;
  }
  class Observer : public CefDevToolsMessageObserver {
   public:
    Observer(DewBrowser* b, std::shared_ptr<RoutedDevToolsSessions> routes) : browser_(b), routes_(std::move(routes)) {}
    // Messages on sessions Dew attached for a client outside Dew go to that client alone, in order, whole.
    bool OnDevToolsMessage(CefRefPtr<CefBrowser> browser, const void* message, size_t message_size) override {
      if (routes_->Empty()) {
        return false;
      }
      const char* bytes = static_cast<const char*>(message);
      std::string session = TopLevelSessionID(bytes, message_size);
      if (session.empty()) {
        return false;
      }
      std::string root = routes_->RootFor(session);
      if (root.empty()) {
        return false;
      }
      NSData* data = [NSData dataWithBytes:message length:message_size];
      // The sessions it attaches are routed from their first message on, which follows this one.
      static const char kAttached[] = "\"Target.attachedToTarget\"";
      static const char kDetached[] = "\"Target.detachedFromTarget\"";
      const bool attached = memmem(bytes, message_size, kAttached, sizeof(kAttached) - 1) != nullptr;
      const bool detached = !attached && memmem(bytes, message_size, kDetached, sizeof(kDetached) - 1) != nullptr;
      if (attached || detached) {
        NSDictionary* d = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        NSDictionary* params = [d isKindOfClass:NSDictionary.class] ? d[@"params"] : nil;
        NSString* child = [params isKindOfClass:NSDictionary.class] ? params[@"sessionId"] : nil;
        if ([child isKindOfClass:NSString.class] && [d[@"method"] isKindOfClass:NSString.class]) {
          if ([d[@"method"] isEqualToString:@"Target.attachedToTarget"]) {
            routes_->Add(ToStd(child), root);
          } else if ([d[@"method"] isEqualToString:@"Target.detachedFromTarget"]) {
            routes_->Remove(ToStd(child));
          }
        }
      }
      DewBrowser* b = browser_;
      NSString* rootID = ToNS(root);
      dispatch_async(dispatch_get_main_queue(), ^{
        [b onRoutedDevToolsMessage:data root:rootID];
      });
      return true;
    }
    void OnDevToolsMethodResult(CefRefPtr<CefBrowser> browser,
                                int message_id,
                                bool success,
                                const void* result,
                                size_t result_size) override {
      std::string json(static_cast<const char*>(result), result_size);
      DewBrowser* b = browser_;
      if (!b) {
        return;
      }
      if (NSThread.isMainThread) {
        [b onDevToolsResult:message_id success:success json:json];
      } else {
        dispatch_async(dispatch_get_main_queue(), ^{
          [b onDevToolsResult:message_id success:success json:json];
        });
      }
    }
    void OnDevToolsEvent(CefRefPtr<CefBrowser> browser,
                         const CefString& method,
                         const void* params,
                         size_t params_size) override {
      std::string m = method.ToString();
      std::string p(static_cast<const char*>(params), params_size);
      DewBrowser* b = browser_;
      dispatch_async(dispatch_get_main_queue(), ^{
        [b onDevToolsEvent:m params:p];
      });
    }

   private:
    __weak DewBrowser* browser_;
    std::shared_ptr<RoutedDevToolsSessions> routes_;
    IMPLEMENT_REFCOUNTING(Observer);
  };
  _devToolsRegistration = _cefBrowser->GetHost()->AddDevToolsMessageObserver(new Observer(self, _routedSessions));
}

- (void)executeDevToolsMethod:(NSString*)method
                   paramsJSON:(NSString*)paramsJSON
                   completion:(void (^)(NSString*, NSString*))completion {
  __weak DewBrowser* weakSelf = self;
  [self whenCreated:^{
    DewBrowser* s = weakSelf;
    if (!s || !s->_cefBrowser) {
      completion(nil, @"browser closed");
      return;
    }
    [s registerDevToolsObserver];
    CefRefPtr<CefDictionaryValue> params;
    if (paramsJSON.length) {
      CefRefPtr<CefValue> v = CefParseJSON(ToStd(paramsJSON), JSON_PARSER_RFC);
      if (v && v->GetType() == VTYPE_DICTIONARY) {
        params = v->GetDictionary();
      }
    }
    int mid = ++s->_nextDevToolsId;
    void (^done)(NSString*, NSString*) = [completion copy];
    s->_devToolsCallbacks[mid] = [done](bool ok, const std::string& json) {
      NSString* str = [[NSString alloc] initWithBytes:json.data() length:json.size() encoding:NSUTF8StringEncoding];
      if (ok) {
        done(str ?: @"{}", nil);
      } else {
        done(nil, str ?: @"devtools error");
      }
    };
    int sent = s->_cefBrowser->GetHost()->ExecuteDevToolsMethod(mid, ToStd(method), params);
    if (sent == 0) {
      s->_devToolsCallbacks.erase(mid);
      done(nil, @"ExecuteDevToolsMethod failed");
      return;
    }
    // Never leave a caller waiting forever (renderer hung, JS dialog open, promise never settles).
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(s->_devToolsTimeout * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      DewBrowser* s2 = weakSelf;
      if (!s2) {
        return;
      }
      auto it = s2->_devToolsCallbacks.find(mid);
      if (it != s2->_devToolsCallbacks.end()) {
        DevToolsCallback cb = it->second;
        s2->_devToolsCallbacks.erase(it);
        Log("browser %ld: DevTools %s timed out", (long)s2->_handleIdentifier, method.UTF8String);
        cb(false, "{\"message\":\"timeout\"}");
      }
    });
  }];
}

- (void)onDevToolsResult:(int)messageId success:(BOOL)success json:(const std::string&)json {
  auto it = _devToolsCallbacks.find(messageId);
  if (it == _devToolsCallbacks.end()) {
    return;
  }
  DevToolsCallback cb = it->second;
  _devToolsCallbacks.erase(it);
  cb(success, json);
}

- (void)onDevToolsEvent:(const std::string&)method params:(const std::string&)params {
  if (_devToolsEventHandler) {
    _devToolsEventHandler(ToNS(method), ToNS(params));
  }
}

- (void)setDevToolsEventHandler:(void (^)(NSString*, NSString*))handler {
  _devToolsEventHandler = [handler copy];
}

- (BOOL)sendDevToolsMessage:(NSData*)json {
  if (!_cefBrowser) {
    return NO;
  }
  [self registerDevToolsObserver];
  return _cefBrowser->GetHost()->SendDevToolsMessage(json.bytes, json.length);
}

- (void)routeDevToolsSession:(NSString*)sessionID handler:(void (^)(NSData*))handler {
  const std::string session = ToStd(sessionID);
  if (handler) {
    [self registerDevToolsObserver];
    _routedSessionHandlers[sessionID] = [handler copy];
    _routedSessions->Add(session, session);
  } else {
    [_routedSessionHandlers removeObjectForKey:sessionID];
    _routedSessions->RemoveRoot(session);
  }
}

- (void)onRoutedDevToolsMessage:(NSData*)message root:(NSString*)root {
  void (^handler)(NSData*) = _routedSessionHandlers[root];
  if (handler) {
    handler(message);
  }
}

- (void)setPendingFileChooserPath:(NSString*)path {
  _pendingFileChooserPath = [path copy];
}

- (void)enableAutoResizeMin:(NSSize)min max:(NSSize)max {
  _autoResize = YES;
  _autoResizeMin = min;
  _autoResizeMax = max;
  __weak DewBrowser* weakSelf = self;
  [self whenCreated:^{
    DewBrowser* s = weakSelf;
    if (s && s->_cefBrowser) {
      // CEF ignores new bounds while auto-resize is on: turn it off first (a no-op the first time).
      CefRefPtr<CefBrowserHost> host = s->_cefBrowser->GetHost();
      host->SetAutoResizeEnabled(false, CefSize(), CefSize());
      host->SetAutoResizeEnabled(true, CefSize((int)s->_autoResizeMin.width, (int)s->_autoResizeMin.height),
                                 CefSize((int)s->_autoResizeMax.width, (int)s->_autoResizeMax.height));
    }
  }];
}

- (void)evaluateJavaScript:(NSString*)script
               userGesture:(BOOL)userGesture
                completion:(void (^)(NSString*, NSString*))completion {
  if (_discarded) {
    completion(nil, @"the page is discarded");  // no document to run in until it loads again
    return;
  }
  NSDictionary* params = @{
    @"expression" : script ?: @"",
    @"returnByValue" : @YES,
    @"awaitPromise" : @YES,
    @"userGesture" : @(userGesture),
    @"allowUnsafeEvalBlockedByCSP" : @YES,
  };
  NSData* data = [NSJSONSerialization dataWithJSONObject:params options:0 error:nil];
  NSString* json = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
  [self executeDevToolsMethod:@"Runtime.evaluate"
                   paramsJSON:json
                   completion:^(NSString* result, NSString* error) {
                     if (!result) {
                       completion(nil, error ?: @"evaluate failed");
                       return;
                     }
                     NSDictionary* d = [NSJSONSerialization JSONObjectWithData:[result dataUsingEncoding:NSUTF8StringEncoding]
                                                                       options:0
                                                                         error:nil];
                     NSDictionary* exc = d[@"exceptionDetails"];
                     if (exc) {
                       NSString* msg = exc[@"exception"][@"description"] ?: exc[@"text"] ?: @"exception";
                       completion(nil, msg);
                       return;
                     }
                     NSDictionary* r = d[@"result"];
                     NSString* type = r[@"type"];
                     if ([type isEqualToString:@"undefined"] || !r) {
                       completion(nil, nil);
                       return;
                     }
                     id value = r[@"value"];
                     if (!value) {
                       // Non-serialisable (DOM node, function...): report its description as a JSON string.
                       NSString* desc = r[@"description"] ?: type ?: @"";
                       NSData* enc = [NSJSONSerialization dataWithJSONObject:@[ desc ] options:0 error:nil];
                       NSString* arr = [[NSString alloc] initWithData:enc encoding:NSUTF8StringEncoding];
                       completion([arr substringWithRange:NSMakeRange(1, arr.length - 2)], nil);
                       return;
                     }
                     NSData* enc = [NSJSONSerialization dataWithJSONObject:@[ value ] options:0 error:nil];
                     NSString* arr = [[NSString alloc] initWithData:enc encoding:NSUTF8StringEncoding];
                     completion([arr substringWithRange:NSMakeRange(1, arr.length - 2)], nil);
                   }];
}

// MARK: Misc page actions

- (void)showDevTools {
  if (!_cefBrowser) {
    return;
  }
  CefWindowInfo info;
  CefBrowserSettings settings;
  _cefBrowser->GetHost()->ShowDevTools(info, nullptr, settings, CefPoint());
}

- (void)runChromeCommand:(int)command {
  if (!_cefBrowser) {
    return;
  }
  DewEngineCore* engine = _engine;
  engine.allowChromeCommands = YES;
  _cefBrowser->GetHost()->ExecuteChromeCommand(command, CEF_WOD_CURRENT_TAB);
  engine.allowChromeCommands = NO;
}

- (void)printPage {
  if (_cefBrowser) {
    DewEngineCore* engine = _engine;
    engine.allowChromeCommands = YES;
    _cefBrowser->GetHost()->Print();
    engine.allowChromeCommands = NO;
  }
}

- (void)viewSource {
  if (!_url) {
    return;
  }
  // The address the page shows (a stand-in's is the address it stands in for, `DewBlockedPageShownURL`), so the new
  // tab opens its stand-in in turn rather than the stand-in's own source.
  NSURL* src = [NSURL URLWithString:[@"view-source:" stringByAppendingString:self.url.absoluteString]];
  [self onOpenURLFromTab:src disposition:DewDispositionNewForegroundTab userGesture:YES];
}

- (void)togglePictureInPicture {
  // Out of the page's Picture in Picture when it has one (its video's, or its Document Picture-in-Picture window: the
  // page reports both as one state, so the button that says "back" must close either). Else the largest playing,
  // PiP-capable video, one that's heard before a muted one (the media
  // session follows the heard one: the card's PiP and its pause act on the same video). requestPictureInPicture()
  // needs transient user activation, hence CDP Runtime.evaluate with userGesture:true.
  static NSString* const kScript =
      @"(async () => {"
       "  if (document.pictureInPictureElement) { await document.exitPictureInPicture(); return 'exited'; }"
       "  try { const w = window.documentPictureInPicture && documentPictureInPicture.window;"
       "    if (w) { w.close(); return 'exited-document'; } } catch (e) {}"
       "  const all = [];"
       "  const collect = (root) => { root.querySelectorAll('video').forEach(v => all.push(v));"
       "    root.querySelectorAll('*').forEach(e => { if (e.shadowRoot) collect(e.shadowRoot); }); };"
       "  collect(document);"
       "  const vids = all.filter(v => v.readyState > 0 && !v.disablePictureInPicture);"
       "  if (!vids.length) return 'no-video';"
       "  const area = v => { const r = v.getBoundingClientRect(); return r.width * r.height; };"
       "  const heard = v => !v.paused && !v.muted && v.volume > 0 ? 1 : 0;"
       "  vids.sort((a, b) => (b.paused ? 0 : 1) - (a.paused ? 0 : 1) || heard(b) - heard(a) || area(b) - area(a));"
       "  if (document.fullscreenElement) { await document.exitFullscreen(); await new Promise(r => setTimeout(r, 500)); }"
       "  await vids[0].requestPictureInPicture(); return 'entered';"
       "})()";
  // A private page's answer stays out of the log (`IsOffTheRecord`): its error text is the page's own.
  const bool offTheRecord = IsOffTheRecord(self, _cefBrowser);
  [self evaluateJavaScript:kScript
               userGesture:YES
                completion:^(NSString* json, NSString* error) {
                  if (offTheRecord) {
                    Log("togglePictureInPicture -> (private)");
                    return;
                  }
                  Log("togglePictureInPicture -> %s %s", json.UTF8String ?: "", error.UTF8String ?: "");
                }];
}

- (void)exitPictureInPicture {
  // Leaving needs no user activation: sent to every frame (a video in another site's frame has its own document's
  // PiP), the Document Picture-in-Picture window closed from the main frame, which alone can open one.
  if (!_cefBrowser || _discarded) {
    return;
  }
  static NSString* const kVideo =
      @"try { if (document.pictureInPictureElement) document.exitPictureInPicture().catch(() => {}); } catch (e) {}";
  static NSString* const kDocument =
      @"try { const w = window.documentPictureInPicture && documentPictureInPicture.window; if (w) w.close(); } catch (e) {}";
  CefRefPtr<CefFrame> main = _cefBrowser->GetMainFrame();
  std::vector<CefString> ids;
  _cefBrowser->GetFrameIdentifiers(ids);
  for (const auto& fid : ids) {
    CefRefPtr<CefFrame> f = _cefBrowser->GetFrameByIdentifier(fid);
    if (!f || !f->IsValid()) {
      continue;
    }
    const bool isMain = main && f->GetIdentifier().ToString() == main->GetIdentifier().ToString();
    f->ExecuteJavaScript(ToStd(isMain ? [kVideo stringByAppendingString:kDocument] : kVideo), "", 0);
  }
}

- (void)exitFullscreen {
  if (_cefBrowser) {
    _cefBrowser->GetHost()->ExitFullscreen(true);
  }
}

- (void)captureSnapshotWithCompletion:(void (^)(NSImage*))completion {
  if (_awaitingDocument) {
    completion(nil);
    return;
  }
  __block BOOL done = NO;
  void (^finish)(NSImage*) = ^(NSImage* img) {
    if (done) {
      return;
    }
    done = YES;
    completion(img);
  };
  // Hidden pages produce no frames; don't wait forever.
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    finish(nil);
  });
  [self executeDevToolsMethod:@"Page.captureScreenshot"
                   paramsJSON:@"{\"format\":\"png\",\"fromSurface\":true}"
                   completion:^(NSString* json, NSString* error) {
                     if (!json) {
                       finish(nil);
                       return;
                     }
                     NSDictionary* d = [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding]
                                                                       options:0
                                                                         error:nil];
                     NSData* png = [[NSData alloc] initWithBase64EncodedString:d[@"data"] ?: @"" options:0];
                     finish(png.length ? [[NSImage alloc] initWithData:png] : nil);
                   }];
}

- (void)close:(BOOL)force {
  if (_closed) {
    return;
  }
  _closeRequestedByApp = YES;
  if (!_cefBrowser) {
    _pendingClose = YES;
    _pendingCloseForce = force;
    if (!_browserView && !_ghostWindow) {
      // Never created (e.g. aborted popup): finish synchronously.
      [self onBeforeClose];
    }
    return;
  }
  _cefBrowser->GetHost()->CloseBrowser(force);
}

// MARK: Chrome dialogs for internal browsers

// Chrome parents its confirmation dialogs (e.g. extension uninstall from the management page) to the browser's
// window and does not show them while that window is off screen. The ghost is alpha 0 and ignores the mouse, so
// ordering it in is invisible to the user and lets Chrome show (and us accept) the dialog.
- (void)setGhostOnScreenForDialogs:(BOOL)on {
  if (!_ghostNSWindow || _closed) {
    return;
  }
  SetGhostOrderingAllowed(_ghostNSWindow, YES);
  if (on) {
    if (!_ghostNSWindow.isVisible) {
      [_ghostNSWindow orderWindow:NSWindowAbove relativeTo:0];
    }
  } else if (!_ghostVisible && _ghostNSWindow.isVisible) {
    [_ghostNSWindow orderOut:nil];
  }
  SetGhostOrderingAllowed(_ghostNSWindow, NO);
}

// MARK: Chrome Web Store install requests

static NSData* DewPNGData(NSData* data);
static id DewFindAcceptButton(NSWindow* dialog);
static BOOL DewAXPress(id node);
static NSString* DewAXString(id node, NSString* attribute);

- (void)webStoreInstallRequested:(NSString*)json {
  NSDictionary* d = [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
  NSString* identifier = [d[@"id"] isKindOfClass:NSString.class] ? d[@"id"] : nil;
  NSNumber* seq = [d[@"seq"] isKindOfClass:NSNumber.class] ? d[@"seq"] : nil;
  if (identifier.length != 32 || !seq) {
    return;
  }
  NSString* name = [d[@"name"] isKindOfClass:NSString.class] ? d[@"name"] : identifier;
  NSMutableArray<NSString*>* permissions = [NSMutableArray array];
  for (id p in [d[@"permissions"] isKindOfClass:NSArray.class] ? d[@"permissions"] : @[]) {
    if ([p isKindOfClass:NSString.class]) {
      [permissions addObject:p];
    }
  }
  NSString* iconString = [d[@"icon"] isKindOfClass:NSString.class] ? d[@"icon"] : @"";
  NSString* manifest = [d[@"manifest"] isKindOfClass:NSString.class] ? d[@"manifest"] : nil;
  __weak DewBrowser* weakSelf = self;
  void (^respond)(BOOL) = ^(BOOL install) {
    DewBrowser* s2 = weakSelf;
    if (!s2 || s2->_closed) {
      return;
    }
    if (install && s2->_profileKind == DewProfileKindIncognito && !s2->_autoApproveStoreInstalls && manifest.length) {
      // A private page is off the record, where Chrome refuses installs (completeInstall: "Apps cannot be installed in
      // guest/incognito mode"): the engine installs it into the shared profile (every workspace's source; the private
      // page's own context runs the shared profile's extensions), then completes the page's call without Chrome.
      [s2->_engine installWebStoreExtensionInSharedProfile:identifier
                                                  manifest:manifest
                                                      name:name
                                                completion:^(BOOL installed, NSString*) {
                                                  DewBrowser* s3 = weakSelf;
                                                  if (!s3 || s3->_closed) {
                                                    return;
                                                  }
                                                  NSString* js = [NSString stringWithFormat:@"window.__dewInstallResume && window.__dewInstallResume(%@, %@)",
                                                                                            seq, installed ? @"'handled'" : @"false"];
                                                  [s3 evaluateJavaScript:js userGesture:YES completion:^(NSString*, NSString*){}];
                                                }];
      return;
    }
    if (install) {
      [s2 showGhostForInstallDialogIfNeeded];
      [s2 acceptChromeDialogWithin:20];
      [s2->_engine suppressPostInstallTabsFor:60];
      // Approved in a workspace with separate cookies: the shared profile (the source for every profile) gets it
      // too, so Dew lists it and the extension sync applies its workspace scope.
      if (s2->_profileKind == DewProfileKindIsolated && !s2->_autoApproveStoreInstalls && manifest.length) {
        [s2->_engine mirrorWebStoreInstallToSharedProfile:identifier
                                                  manifest:manifest
                                                      name:name
                                               fromProfile:s2->_profileIdentifier ?: @"default"];
      }
    }
    NSString* script = [NSString stringWithFormat:@"window.__dewInstallResume && window.__dewInstallResume(%@, %@)", seq,
                                                   install ? @"true" : @"false"];
    [s2 evaluateJavaScript:script
               userGesture:YES
                completion:^(NSString* json, NSString* error) {
                  // The page's call is gone (it navigated away, or the store reloaded): Chrome shows no dialog.
                  if (install && ![json isEqualToString:@"true"]) {
                    Log("webstore: the page's install call couldn't resume (%s); no Chrome dialog is coming",
                        (json ?: error ?: @"no result").UTF8String);
                    [weakSelf endInstallDialogSearch];
                  }
                }];
  };
  const dew::extprompts::StoreCall call =
      dew::extprompts::StoreCallOf(DewEngineAsksExtensionPrompts(), DewManifestIsPossibleTheme(manifest));
  if (call == dew::extprompts::StoreCall::kDeclineTheme) {
    // A theme (or possibly one: a manifest Dew can't read with the key): never installed, on any engine. The page's call
    // ends as cancelled, so the store's button is as it was, and the app says why (not for an engine-internal page,
    // which nobody sees; the extension sync never asks for one, since Dew lists only extensions).
    Log("webstore: %s is a theme; declined", identifier.UTF8String);
    respond(NO);
    if (!_autoApproveStoreInstalls) {
      DewExtensionInstallRequest* notice = [[DewExtensionInstallRequest alloc] initWithID:identifier
                                                                                   name:name
                                                                                   icon:nil
                                                                            permissions:@[]
                                                                                handler:nil];
      notice.declinedTheme = YES;
      [notice respondInstall:NO];  // already answered: any answer of the app's does nothing
      [_engine.delegate engine:_engine extensionInstallRequest:notice];
    }
    return;
  }
  if (call == dew::extprompts::StoreCall::kToChrome &&
      !(_profileKind == DewProfileKindIncognito && !_autoApproveStoreInstalls && manifest.length)) {
    // Chromium asks Dew itself once its own checks pass (patch 0032, -chromeAsksInstall:), with what it will grant, and
    // makes no dialog: the page's call goes on now. An engine-internal store page's installs are answered by what the
    // engine expected (DewExpectChromeExtensionPrompt). A private page keeps the path above: Chrome can't install there.
    if (!_autoApproveStoreInstalls) {
      if (!_storeInstallsAsked) {
        _storeInstallsAsked = [NSMutableDictionary dictionary];
      }
      _storeInstallsAsked[identifier] = @{ @"icon" : iconString, @"manifest" : manifest ?: @"" };
    }
    NSString* script = [NSString stringWithFormat:@"window.__dewInstallResume && window.__dewInstallResume(%@, true)", seq];
    [self evaluateJavaScript:script
                 userGesture:YES
                  completion:^(NSString* json, NSString* error) {
                    if (![json isEqualToString:@"true"]) {
                      Log("webstore: the page's install call couldn't resume (%s)", (json ?: error ?: @"no result").UTF8String);
                    }
                  }];
    return;
  }
  if (_autoApproveStoreInstalls) {
    // Engine-internal store page (extension sync): no Dew prompt, the app already chose these extensions.
    respond(YES);
    return;
  }
  [self deliverInstallRequest:identifier name:name permissions:permissions icon:iconString final:NO respond:respond];
}

/// The app's install prompt for `identifier`, with the store's icon (`iconString`: a data: or https: URL, or empty).
- (void)deliverInstallRequest:(NSString*)identifier
                         name:(NSString*)name
                  permissions:(NSArray<NSString*>*)permissions
                         icon:(NSString*)iconString
                        final:(BOOL)final
                      respond:(void (^)(BOOL))respond {
  __weak DewBrowser* weakSelf = self;
  void (^deliver)(NSData*) = ^(NSData* icon) {
    DewBrowser* s = weakSelf;
    if (!s || s->_closed) {
      respond(NO);
      return;
    }
    DewExtensionInstallRequest* request = [[DewExtensionInstallRequest alloc] initWithID:identifier
                                                                                  name:name
                                                                                  icon:icon
                                                                           permissions:permissions
                                                                               handler:respond];
    request.finalConfirmation = final;
    [s->_engine.delegate engine:s->_engine extensionInstallRequest:request];
  };
  NSData* inlineIcon = nil;
  NSRange comma = [iconString rangeOfString:@","];
  if ([iconString hasPrefix:@"data:image/"] && comma.location != NSNotFound &&
      [[iconString substringToIndex:comma.location] hasSuffix:@";base64"]) {
    inlineIcon = [[NSData alloc] initWithBase64EncodedString:[iconString substringFromIndex:comma.location + 1]
                                                     options:NSDataBase64DecodingIgnoreUnknownCharacters];
  }
  NSURL* iconURL = [iconString hasPrefix:@"https://"] ? [NSURL URLWithString:iconString] : nil;
  if (inlineIcon || !iconURL) {
    deliver(DewPNGData(inlineIcon));
    return;
  }
  NSURLRequest* req = [NSURLRequest requestWithURL:iconURL cachePolicy:NSURLRequestUseProtocolCachePolicy timeoutInterval:3];
  [[NSURLSession.sharedSession dataTaskWithRequest:req
                                 completionHandler:^(NSData* data, NSURLResponse*, NSError*) {
                                   dispatch_async(dispatch_get_main_queue(), ^{
                                     deliver(DewPNGData(data));
                                   });
                                 }] resume];
}

- (void)chromeAsksInstall:(DewChromeExtensionPrompt*)prompt {
  NSString* identifier = prompt.extensionID;
  NSDictionary* asked = identifier.length ? _storeInstallsAsked[identifier] : nil;
  if (identifier.length) {
    [_storeInstallsAsked removeObjectForKey:identifier];
  }
  Log("webstore: Chrome asks to confirm the install of %s (%lu permission line(s); %s)", identifier.UTF8String,
      (unsigned long)prompt.lines.count, asked ? "the page's call" : "no call of the store's seen");
  NSString* manifest = asked[@"manifest"];
  __weak DewBrowser* weakSelf = self;
  void (^respond)(BOOL) = ^(BOOL install) {
    DewBrowser* s = weakSelf;
    if (!install || !s || s->_closed) {
      [prompt answer:NO];
      return;
    }
    [prompt answer:YES];
    [s->_engine suppressPostInstallTabsFor:60];
    // Approved in a workspace with separate cookies: the shared profile (the source for every profile) gets it too, so
    // Dew lists it and the extension sync applies its workspace scope.
    if (s->_profileKind == DewProfileKindIsolated && manifest.length) {
      [s->_engine mirrorWebStoreInstallToSharedProfile:identifier
                                              manifest:manifest
                                                  name:prompt.name
                                           fromProfile:s->_profileIdentifier ?: @"default"];
    }
  };
  [self deliverInstallRequest:identifier
                         name:prompt.name
                  permissions:prompt.lines
                         icon:asked[@"icon"] ?: @""
                        final:YES
                      respond:respond];
}

static NSData* DewPNGData(NSData* data) {
  if (!data.length) {
    return nil;
  }
  NSBitmapImageRep* rep = [NSBitmapImageRep imageRepWithData:data];
  return rep ? [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] : nil;
}

// Chrome shows its own confirmation after webstorePrivate.beginInstallWithManifest3 (and management.uninstall or
// enabling an extension with new permissions from the internal management page) — a Views dialog window. Dew already asked the user, so the engine keeps that dialog invisible and
// presses its accept button after Chrome's anti-clickjacking delay. If that doesn't work within the budget the
// dialog is made visible so the user can answer it.
NSInteger DewActiveDialogAcceptors = 0;

// A page that isn't in a window on screen (a page behind another, or not shown yet) gets Chrome's dialog as a sheet of
// its own Chrome window, the ghost, and Chrome keeps that sheet hidden while the ghost is off screen
// (NativeWidgetNSWindowBridge waits for a hidden parent): the acceptor never saw it, the store's button kept spinning,
// and the dialog appeared, unanswered, whenever the page was shown later. Such a page's ghost is ordered in for the
// dialog (invisible and click-through, as for the engine's own store and management pages) until the dialog is gone.
// A page in Dew's window gets the dialog as a window of its own (WebContentsViewMac::GetTopLevelNativeWindow is then
// Dew's window, which isn't Chrome's), so nothing is needed there.
- (void)showGhostForInstallDialogIfNeeded {
  if (!_ghostNSWindow || _closed || _ghostShownForInstallDialog) {
    return;
  }
  NSWindow* chromeParent = _webContentsView.window ?: _ghostNSWindow;
  if (chromeParent != _ghostNSWindow || _ghostNSWindow.isVisible) {
    return;
  }
  Log("webstore: page %ld isn't on screen; its Chrome window is ordered in (invisible) for Chrome's install dialog",
      (long)_handleIdentifier);
  _ghostShownForInstallDialog = YES;
  [self setGhostOnScreenForDialogs:YES];
}

- (void)endGhostForInstallDialog:(NSWindow*)dialog {
  if (!_ghostShownForInstallDialog) {
    return;
  }
  if (!_closed && dialog.isVisible) {
    // Shown to the user: a sheet of the ghost, lost if the ghost goes now. Wait until it's answered.
    __weak DewBrowser* weakSelf = self;
    __weak NSWindow* weakDialog = dialog;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      [weakSelf endGhostForInstallDialog:weakDialog];
    });
    return;
  }
  _ghostShownForInstallDialog = NO;
  [self setGhostOnScreenForDialogs:NO];
}

// The page's install call ended or never resumed: an acceptor still searching stops (a dialog already found is pressed
// as usual), so it doesn't hold, or press, another Chromium window shown in the remaining seconds.
- (void)endInstallDialogSearch {
  if (_endInstallDialogSearch) {
    _endInstallDialogSearch();
  }
}

- (void)acceptChromeDialogWithin:(NSTimeInterval)budget {
  DewActiveDialogAcceptors++;
  g_dialogAcceptorsSearching++;
  __block BOOL searching = YES;
  __block BOOL searchEnded = NO;
  __block BOOL clickThrough = YES;
  void (^endSearch)(void) = ^{
    searchEnded = YES;
  };
  _endInstallDialogSearch = endSearch;
  NSMutableSet<NSValue*>* known = [NSMutableSet set];
  for (NSWindow* w in NSApp.windows) {
    [known addObject:[NSValue valueWithNonretainedObject:w]];
  }
  NSDate* deadline = [NSDate dateWithTimeIntervalSinceNow:budget];
  __weak DewBrowser* weakSelf = self;
  __block NSWindow* dialog = nil;
  __block NSDate* seenAt = nil;
  __block NSDate* lastPressAt = nil;
  __block int loggedButton = 0;
  __block int presses = 0;
  // Chrome's InputEventActivationProtector ignores a press within the double-click interval of the dialog being shown
  // AND any press within that interval of the previous one ("rapid repeat"). Pressing every tick (150 ms) therefore
  // kept failing forever once the first press was early; presses are spaced by more than the interval instead.
  const NSTimeInterval cooldown = MAX(0.5, NSEvent.doubleClickInterval) + 0.15;
  __block NSWindow* previousKey = NSApp.keyWindow;
  __block void (^tick)(void);
  void (^finish)(BOOL) = ^(BOOL accepted) {
    DewBrowser* s = weakSelf;
    if (searching) {
      searching = NO;
      g_dialogAcceptorsSearching = MAX(0, g_dialogAcceptorsSearching - 1);
    }
    if (dialog) {
      objc_setAssociatedObject(dialog, kPickedDialogKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (g_dialogAcceptorsSearching == 0) {
      for (NSWindow* w in MarkedAtShow().allObjects) {
        if (w != dialog && IsAcceptingDialog(w) && ![objc_getAssociatedObject(w, kPickedDialogKey) boolValue]) {
          const BOOL ignores = WantsIgnoresMouse(w);
          SetAcceptingDialog(w, NO);
          w.ignoresMouseEvents = ignores;  // as Chromium had it: a non-interactive overlay stays one
          w.alphaValue = 1;
        }
      }
      [MarkedAtShow() removeAllObjects];
    }
    if (dialog && !accepted && dialog.isVisible) {
      objc_setAssociatedObject(dialog, kBackgroundDialogNeedsUserKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
      SetAcceptingDialog(dialog, NO);
      dialog.ignoresMouseEvents = NO;
      dialog.alphaValue = 1;  // let the user answer Chrome's dialog
      [dialog makeKeyWindow];
      if (NSApp.isActive) {
        [dialog orderFront:nil];  // not left under another app's window when Dew came forward while it was pressed
      } else {
        RememberShownBehind(dialog);  // comes forward with Dew
      }
    }
    [s endGhostForInstallDialog:dialog];
    if (accepted && !s.autoApproveStoreInstalls && previousKey && previousKey.isVisible && !IsGhost(previousKey)) {
      [previousKey makeKeyWindow];
    }
    if (s) {
      s->_lastInstallDialogResult = accepted ? @"accepted" : (dialog ? @"shown-to-user" : @"no-dialog");
      s->_lastInstallDialogClickThrough = dialog && clickThrough;
      if (s->_endInstallDialogSearch == endSearch) {
        s->_endInstallDialogSearch = nil;
      }
    }
    if (tick) {
      DewActiveDialogAcceptors = MAX(0, DewActiveDialogAcceptors - 1);
    }
    tick = nil;
  };
  tick = ^{
    DewBrowser* s = weakSelf;
    if (!s || s->_closed) {
      finish(NO);
      return;
    }
    if (!dialog && searchEnded) {
      finish(NO);
      return;
    }
    if (!dialog) {
      for (NSWindow* w in NSApp.windows) {
        // An extension's own confirmation (permissions.request, uninstallSelf) is Dew's prompt's to answer, never an
        // acceptor's (its "Remove" would be pressed as an uninstall's); nor is Chrome UI of an adopted window.
        if ([known containsObject:[NSValue valueWithNonretainedObject:w]] || IsGhost(w) || !w.isVisible ||
            DewIsHeldExtensionPrompt(w) || DewLooksLikeExtensionPrompt(w) || IsSuppressedOverlay(w) ||
            IsChromeUIOfAdoptedWindow(w)) {
          continue;
        }
        // Chrome's browser-modal dialog: the first new Views window after the approval.
        NSWindow* parent = w.parentWindow;
        if ([NSStringFromClass(w.class) containsString:@"NativeWidgetMacNSWindow"]) {
          Log("webstore: Chrome install dialog %s parent=%s frame=%s", NSStringFromClass(w.class).UTF8String,
              parent ? NSStringFromClass(parent.class).UTF8String : "none", NSStringFromRect(w.frame).UTF8String);
          dialog = w;
          seenAt = [NSDate date];
          Log("background-install focus: automatic=%d parent=%s sheet=%s parentOwner=%d sheetOwner=%d guarded=%d",
              s->_autoApproveStoreInstalls,
              w.parentWindow ? NSStringFromClass(w.parentWindow.class).UTF8String : "nil",
              w.sheetParent ? NSStringFromClass(w.sheetParent.class).UTF8String : "nil",
              GhostOwner(w.parentWindow).autoApproveStoreInstalls, GhostOwner(w.sheetParent).autoApproveStoreInstalls,
              IsBackgroundInstallDialog(w));
          // Nearly invisible but not fully transparent: Chrome ignores presses on dialogs it considers occluded or
          // shown less than a double-click interval ago (InputEventActivationProtector).
          SetAcceptingDialog(dialog, YES);
          objc_setAssociatedObject(dialog, kPickedDialogKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
          if (searching) {
            searching = NO;
            g_dialogAcceptorsSearching = MAX(0, g_dialogAcceptorsSearching - 1);
          }
          break;
        }
      }
    } else if (DewIsHeldExtensionPrompt(dialog) || DewLooksLikeExtensionPrompt(dialog)) {
      // Picked before its contents could be read, and it's an extension's own confirmation (Dew's prompt answers it):
      // never pressed or made key here; this acceptor looks for its own dialog again.
      Log("chrome dialog: the window picked is an extension's own confirmation; looking further");
      objc_setAssociatedObject(dialog, kPickedDialogKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
      [known addObject:[NSValue valueWithNonretainedObject:dialog]];
      dialog = nil;
      seenAt = nil;
      if (!searching) {  // searching again: windows shown meanwhile are held as its dialog may be
        searching = YES;
        g_dialogAcceptorsSearching++;
      }
    } else if (!dialog.isVisible) {
      finish(YES);
      return;
    } else {
      if (!dialog.isKeyWindow && !IsBackgroundInstallDialog(dialog)) {
        [dialog makeKeyWindow];
      }
      if (-seenAt.timeIntervalSinceNow > cooldown && (!lastPressAt || -lastPressAt.timeIntervalSinceNow > cooldown)) {
        id button = DewFindAcceptButton(dialog);
        NSString* title = DewAXString(button, NSAccessibilityTitleAttribute) ?: DewAXString(button, NSAccessibilityDescriptionAttribute);
        if (!dialog.ignoresMouseEvents || dialog.alphaValue > kAcceptingDialogAlpha + 0.001) {
          clickThrough = NO;  // a click at the dialog's place would have reached it
        }
        BOOL pressed = button ? DewAXPress(button) : NO;
        if (pressed) {
          lastPressAt = [NSDate date];
          presses++;
        }
        if (!loggedButton || (pressed && loggedButton == 1) || presses == 2) {
          loggedButton = pressed ? 2 : 1;
          Log("chrome dialog: key=%d accept button=%s pressed=%d (press %d)", dialog.isKeyWindow,
              (title ?: @"(none)").UTF8String, pressed, presses);
        }
      }
    }
    if (deadline.timeIntervalSinceNow < 0) {
      finish(NO);
      return;
    }
    void (^next)(void) = tick;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      if (next) {
        next();
      }
    });
  };
  tick();
}

// Accessibility helpers tolerant of Chromium's AX objects (AXPlatformNodeCocoa implements only part of the
// NSAccessibility protocol; the legacy attribute API is the common denominator).
static id DewAXAttribute(id node, NSString* attribute) {
  @try {
    if ([node respondsToSelector:@selector(accessibilityAttributeValue:)]) {
      return [node accessibilityAttributeValue:attribute];
    }
  } @catch (NSException*) {
  }
  return nil;
}

static NSArray* DewAXChildren(id node) {
  @try {
    if ([node respondsToSelector:@selector(accessibilityChildren)]) {
      NSArray* c = [node accessibilityChildren];
      if (c.count) {
        return c;
      }
    }
  } @catch (NSException*) {
  }
  id c = DewAXAttribute(node, NSAccessibilityChildrenAttribute);
  return [c isKindOfClass:NSArray.class] ? c : @[];
}

static NSString* DewAXString(id node, NSString* attribute) {
  id v = DewAXAttribute(node, attribute);
  return [v isKindOfClass:NSString.class] ? v : nil;
}

static BOOL DewAXPress(id node) {
  @try {
    if ([node respondsToSelector:@selector(isAccessibilityEnabled)] && ![node isAccessibilityEnabled]) {
      return NO;  // e.g. Chrome's install button during its anti-clickjacking delay
    }
    if ([node respondsToSelector:@selector(accessibilityPerformPress)]) {
      return [node accessibilityPerformPress];
    }
    if ([node respondsToSelector:@selector(accessibilityPerformAction:)]) {
      [node accessibilityPerformAction:NSAccessibilityPressAction];
      return YES;
    }
  } @catch (NSException*) {
  }
  return NO;
}

// The dialog's accept button: a known label (Chrome's IDS_EXTENSION_PROMPT_INSTALL_BUTTON_*, the uninstall prompt's
// "Remove", the re-enable prompt's IDS_EXTENSION_PROMPT_RE_ENABLE_BUTTON), else the trailing button of the button row
// (macOS order is Cancel, OK).
static id DewFindAcceptButton(NSWindow* dialog) {
  NSMutableArray* buttons = [NSMutableArray array];
  NSMutableArray* stack = [NSMutableArray arrayWithObject:dialog];
  NSUInteger visited = 0;
  while (stack.count && visited < 2000) {
    id node = stack.firstObject;
    [stack removeObjectAtIndex:0];
    visited++;
    if (node != dialog && [DewAXString(node, NSAccessibilityRoleAttribute) isEqualToString:NSAccessibilityButtonRole]) {
      [buttons addObject:node];
    }
    [stack addObjectsFromArray:DewAXChildren(node)];
  }
  for (id b in buttons) {
    NSString* title = DewAXString(b, NSAccessibilityTitleAttribute) ?: DewAXString(b, NSAccessibilityDescriptionAttribute);
    if ([title isEqualToString:@"Add extension"] || [title isEqualToString:@"Add app"] || [title isEqualToString:@"Add theme"] ||
        [title isEqualToString:@"Install"] || [title isEqualToString:@"Remove"] || [title isEqualToString:@"Re-enable"]) {
      return b;
    }
  }
  return buttons.lastObject;
}

// MARK: File drag test hook

- (BOOL)testDragFileOverPage:(NSString*)path {
  // The engine moves the page's WebContentsViewCocoa out of the ghost into its own host view.
  NSView* view = _webContentsView;
  if (![view respondsToSelector:@selector(draggingEntered:)]) {
    Log("test drag: no web contents view");
    return NO;
  }
  NSPasteboard* pb = [NSPasteboard pasteboardWithUniqueName];
  [pb clearContents];
  [pb writeObjects:@[ [NSURL fileURLWithPath:path] ]];
  DewTestDraggingInfo* info = [DewTestDraggingInfo new];
  info.pasteboard = pb;
  info.window = view.window;
  info.location = [view convertPoint:NSMakePoint(NSMidX(view.bounds), NSMidY(view.bounds)) toView:nil];
  NSDragOperation op = [(id<NSDraggingDestination>)view draggingEntered:info];
  if ([view respondsToSelector:@selector(draggingUpdated:)]) {
    op = [(id<NSDraggingDestination>)view draggingUpdated:info];
  }
  Log("test drag: %s over %s (%s in %s): op=%lu", path.lastPathComponent.UTF8String, NSStringFromClass(view.class).UTF8String,
      NSStringFromRect(view.frame).UTF8String, NSStringFromClass(view.window.class).UTF8String, (unsigned long)op);
  _testDraggingInfo = info;
  _testDragView = view;
  return YES;
}

- (void)testEndFileDrag {
  if (_testDragView && _testDraggingInfo && [_testDragView respondsToSelector:@selector(draggingExited:)]) {
    [(id<NSDraggingDestination>)_testDragView draggingExited:(id<NSDraggingInfo>)_testDraggingInfo];
  }
  _testDraggingInfo = nil;
  _testDragView = nil;
}

// MARK: Context menu test hooks

- (void)setContextMenuTestAutoSelect:(NSString*)title {
  _contextAutoSelect = [title copy];
  _contextAutoSelectArmed = YES;
}

- (void)recordContextMenuTitles:(NSArray<NSString*>*)titles {
  _lastContextMenu = [titles copy];
}

static NSMenuItem* FindMenuItem(NSMenu* menu, NSString* title) {
  for (NSMenuItem* it in menu.itemArray) {
    if ([it.title isEqualToString:title]) {
      return it;
    }
    if (it.submenu) {
      if (NSMenuItem* r = FindMenuItem(it.submenu, title)) {
        return r;
      }
    }
  }
  return nil;
}

- (NSInteger)takeContextMenuAutoSelectForTitles:(NSArray<NSString*>*)titles menu:(NSMenu*)menu {
  if (!_contextAutoSelectArmed) {
    return NSNotFound;
  }
  _contextAutoSelectArmed = NO;
  NSMenuItem* item = _contextAutoSelect ? FindMenuItem(menu, _contextAutoSelect) : nil;
  return item ? item.tag : -1;
}

// MARK: Diagnostics

static void DewDumpLayer(CALayer* layer, int depth, NSMutableString* out) {
  if (depth > 8) {
    return;
  }
  [out appendFormat:@"%*s[L %@ %@ hidden=%d opacity=%.2f contents=%d sublayers=%lu]\n", depth * 2, "",
                    NSStringFromClass(layer.class), NSStringFromRect(NSRectFromCGRect(layer.frame)), layer.hidden,
                    layer.opacity, layer.contents != nil, (unsigned long)layer.sublayers.count];
  for (CALayer* sub in layer.sublayers) {
    if ([sub.delegate isKindOfClass:NSView.class]) {
      continue;  // a subview's backing layer: dumped with the view
    }
    DewDumpLayer(sub, depth + 1, out);
  }
}

static void DewDumpView(NSView* v, int depth, NSMutableString* out) {
  if (depth > 10) {
    return;
  }
  CALayer* layer = v.layer;
  [out appendFormat:@"%*s%@ %@ hidden=%d wantsLayer=%d layer=%@%@ sublayers=%lu\n", depth * 2, "", NSStringFromClass(v.class),
                    NSStringFromRect(v.frame), v.hidden, v.wantsLayer, layer ? NSStringFromClass(layer.class) : @"-",
                    layer ? (layer.delegate == (id)v ? @"(backed)" : @"(hosted)") : @"", (unsigned long)layer.sublayers.count];
  for (CALayer* sub in layer.sublayers) {
    if (![sub.delegate isKindOfClass:NSView.class]) {
      DewDumpLayer(sub, depth + 1, out);
    }
  }
  for (NSView* sub in v.subviews) {
    DewDumpView(sub, depth + 1, out);
  }
}

- (NSString*)viewTreeDump {
  NSMutableString* out = [NSMutableString string];
  NSView* top = _hostView;
  for (int i = 0; i < 2 && top.superview; ++i) {
    top = top.superview;
  }
  if (top) {
    DewDumpView(top, 0, out);
  }
  if (_ghostNSWindow.contentView) {
    [out appendString:@"-- ghost content view --\n"];
    DewDumpView(_ghostNSWindow.contentView, 0, out);
  }
  return out;
}

- (NSDictionary<NSString*, id>*)debugInfo {
  NSMutableDictionary* d = [NSMutableDictionary dictionary];
  d[@"handle"] = @(_handleIdentifier);
  d[@"discarded"] = @(_discarded);
  d[@"awaitingDocument"] = @(_awaitingDocument);
  d[@"lastInstallDialogResult"] = _lastInstallDialogResult ?: @"";
  d[@"chromeAsksExtensionPrompts"] = @(DewEngineAsksExtensionPrompts());
  d[@"viewsDialogWindowsMade"] = @(DewViewsDialogWindowsMade());
  d[@"nativeFormSignalRenderer"] = _nativeFormSignalRenderer ?: @"";
  d[@"lastInstallDialogClickThrough"] = @(_lastInstallDialogClickThrough);
  d[@"cefId"] = @(self.cefIdentifier);
  d[@"reparented"] = @(_compositorView.superview == _container && _webContentsView.superview == _container);
  d[@"reattachCount"] = @(_reattachCount);
  d[@"topColorSampleCount"] = @(_topColorSampleCount);
  d[@"topSampleGeometryDiscards"] = @(_topSampleGeometryDiscards);
  d[@"topSampleScrollDiscards"] = @(_topSampleScrollDiscards);
  d[@"pageScrolledFromTop"] = @(_pageScrolledFromTop);
  d[@"underBar"] = _underBarTop ? @"top" : _underBarColor ? _underBarColor.description : @"";
  d[@"acceptedTopKey"] = _acceptedTopKey ?: @"";
  d[@"pageScrollSettled"] = @(_pageScrollSettled);
  d[@"topSampleReuses"] = @(_topSampleReuses);
  d[@"topSampleBackoffs"] = @(_topSampleBackoffs);
  d[@"topChurnInterval"] = @(_topChurnInterval);
  d[@"topSampleInputDeferrals"] = @(_topSampleInputDeferrals);
  d[@"topSampleProtectedHolds"] = @(_topSampleProtectedHolds);
  d[@"topSampleMotionHolds"] = @(_topSampleMotionHolds);
  d[@"hasProtectedVideo"] = @(_hasProtectedVideo);
  d[@"topSampleWanted"] = @(_topSampleWanted);
  d[@"lastTopSampleSurfaceWidth"] = @(_lastTopSampleSurfaceWidth);
  d[@"lastTopSampleExpectedWidth"] = @(_lastTopSampleExpectedWidth);
  d[@"topStripAnalysisMicros"] = @(_topStripAnalysisMicros);
  d[@"pagePictureCount"] = @(_pagePictureCount);
  d[@"pagePictureMicros"] = @(_pagePictureMicros);
  d[@"pagePictureBytes"] = @(_lastPictureData.length);
  d[@"unresponsiveReports"] = @(_unresponsiveReports);
  d[@"topEdgeMeasureMicros"] = @(_topEdgeMeasureMicros);
  d[@"pageColorReportCount"] = @(_pageColorReportCount);
  d[@"extensionPriority"] = dew::ExtensionPriorityMode();  // engine-wide: lease, broad or none
  int leased = 0, boosted = 0;
  if (dew::ExtensionLease().state && dew::ExtensionLease().state(&leased, &boosted)) {
    d[@"extensionLeases"] = @(leased);  // engine-wide (patch 0016)
    d[@"extensionLeaseBoostedWorkers"] = @(boosted);
  }
  d[@"reparentMs"] = @(_reparentedAtMs > 0 ? _reparentedAtMs - _createdAtMs : -1);
  if (_foreignWindow) {
    // Chrome's own UI must stay out of the host view: the web contents fill it exactly.
    d[@"foreignInsetTop"] = @(_insets.top);
    d[@"foreignInsets"] = [NSString stringWithFormat:@"t=%.0f l=%.0f b=%.0f r=%.0f", _insets.top, _insets.left,
                                                     _insets.bottom, _insets.right];
    d[@"foreignInsetsMeasured"] = @(_foreignInsetsMeasured);
    d[@"foreignInsetsFirst"] = [NSString stringWithFormat:@"t=%.0f l=%.0f b=%.0f r=%.0f", _firstInsets.top,
                                                          _firstInsets.left, _firstInsets.bottom, _firstInsets.right];
    d[@"foreignInsetsFirstZero"] = @(_foreignInsetsMeasured && _firstInsets.top < 0.5 && _firstInsets.left < 0.5 &&
                                     _firstInsets.bottom < 0.5 && _firstInsets.right < 0.5);
    d[@"foreignInsetMaxTop"] = @(_maxInsetTop);
    d[@"foreignInsetUpdates"] = @(_foreignInsetUpdates);
    d[@"foreignLayoutRateLimited"] = @(_foreignLayoutRateLimited);
    for (NSString* verdict in @[ @"kept", @"bubble", @"overlay" ]) {
      d[[@"chromeUIWindows." stringByAppendingString:verdict]] = _chromeUIWindows[verdict] ?: @0;
    }
    if (_webContentsView.superview == _container && _hostView) {
      NSRect inHost = [_hostView convertRect:_webContentsView.bounds fromView:_webContentsView];
      NSRect b = _hostView.bounds;
      d[@"webContentsInHost"] = NSStringFromRect(inHost);
      d[@"webContentsFillHost"] = @(fabs(NSMinX(inHost) - NSMinX(b)) < 1 && fabs(NSMinY(inHost) - NSMinY(b)) < 1 &&
                                    fabs(inHost.size.width - b.size.width) < 1 && fabs(inHost.size.height - b.size.height) < 1);
    }
  }
  d[@"ghostVisible"] = @(_ghostVisible);
  d[@"ghostWindowVisible"] = @(_ghostNSWindow.isVisible);
  d[@"ghostKeyCapable"] = @(_ghostNSWindow.canBecomeKeyWindow);
  d[@"ghostAlpha"] = @(_ghostNSWindow.alphaValue);
  d[@"ghostIsChild"] = @(_ghostNSWindow.parentWindow != nil);
  d[@"ghostParentIsHost"] = @(_ghostNSWindow.parentWindow == _hostView.window && _hostView.window != nil);
  d[@"ghostClass"] = _ghostNSWindow ? NSStringFromClass(object_getClass(_ghostNSWindow)) : @"";
  if (_ghostNSWindow) {
    d[@"ghostFrame"] = NSStringFromRect(_ghostNSWindow.frame);
  }
  if (_hostView.window) {
    NSRect r = [_hostView.window convertRectToScreen:[_hostView convertRect:_hostView.bounds toView:nil]];
    d[@"hostScreenFrame"] = NSStringFromRect(r);
  }
  d[@"wcvFrame"] = NSStringFromRect(_webContentsView.frame);
  if (NSView* rwhv = _webContentsView ? FindSubviewOfClass(_webContentsView, @"RenderWidgetHostViewCocoa", 0) : nil) {
    d[@"rwhvFrame"] = NSStringFromRect(rwhv.frame);
    d[@"rwhvSuperIsWcv"] = @(rwhv.superview == _webContentsView);
    d[@"rwhvWindowIsHost"] = @(rwhv.window == _hostView.window && rwhv.window != nil);
    d[@"rwhvHidden"] = @(rwhv.isHiddenOrHasHiddenAncestor);
    d[@"wcvSubviews"] = @(_webContentsView.subviews.count);
  }
  d[@"containerFrame"] = NSStringFromRect(_container.frame);
  d[@"fillCorrections"] = @(_fillCorrections);
  d[@"hostViewFrame"] = NSStringFromRect(_hostView.frame);
  d[@"wcvHidden"] = @(_webContentsView.isHiddenOrHasHiddenAncestor);
  d[@"firstResponderInside"] = @(_hasFocus);
  d[@"focusReleasedOnHide"] = @(_focusReleasedOnHide);
  d[@"focusReleasedAfterHide"] = @(_focusReleasedAfterHide);
  d[@"keySearchesSkipped"] = @(g_keySearchesSkipped);
  d[@"current"] = @(_current);
  d[@"lastContextMenu"] = _lastContextMenu ?: @[];
  d[@"visible"] = @(_active);
  d[@"ghostIsKey"] = @(_ghostNSWindow.isKeyWindow);
  d[@"ghostOnActiveSpace"] = @(_ghostNSWindow.isOnActiveSpace);
  d[@"ghostBackingScale"] = @(_ghostNSWindow.backingScaleFactor);
  d[@"hostBackingScale"] = @(_hostView.window.backingScaleFactor);
  return d;
}

@end
