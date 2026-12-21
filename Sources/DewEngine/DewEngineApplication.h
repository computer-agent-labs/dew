#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN

/// NSApplication subclass implementing CEF's CefAppProtocol (required by Chromium on macOS).
/// The app's principal class must inherit from this.
@interface DewEngineApplication : NSApplication
/// Marks `event` as activity for the message pump's bound (DewPumpBound.h) unless it is an AppKit, system, application or
/// periodic event. `sendEvent:` does it itself; a subclass that returns before calling super calls this first.
+ (void)notePumpActivityForEvent:(NSEvent*)event;
@end

/// Activity for the message pump's bound: for 2 s after, it keeps its 33 ms busy bound (DewPumpBound.h). For what
/// doesn't pass through `-[DewEngineApplication sendEvent:]`: a dew command, a link from another app. Any thread.
FOUNDATION_EXTERN void DewPumpNoteActivity(void) NS_SWIFT_NAME(notePumpActivity());

/// Pure-C POSIX `F_RDADVISE` background read-ahead via `dispatch_async_f`, with zero Swift/ObjC/ARC heap activity
/// across `dlopen(CEF)`'s PartitionAlloc malloc-zone swap.
FOUNDATION_EXTERN void DewPrefaultFileAsync(const char* path) NS_SWIFT_NAME(prefaultFileAsync(_:));

/// `[NSApp sendAction:action to:nil from:sender]`, with an Objective-C exception the action raises caught and returned
/// (nil when it raised none) instead of ending the app. Swift can't catch one, and one mustn't unwind through Swift
/// frames, so the send itself happens here. Main thread.
FOUNDATION_EXTERN NSException* _Nullable DewSendActionCatchingException(SEL action, id _Nullable sender)
    NS_SWIFT_NAME(sendActionCatchingException(_:from:));

NS_ASSUME_NONNULL_END
