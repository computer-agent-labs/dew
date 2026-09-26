#import "DewEngineApplication.h"

#include "include/cef_application_mac.h"

@interface DewEngineApplication () <CefAppProtocol> {
  BOOL _handlingSendEvent;
}
@end

@implementation DewEngineApplication

- (BOOL)isHandlingSendEvent {
  return _handlingSendEvent;
}

- (void)setHandlingSendEvent:(BOOL)handlingSendEvent {
  _handlingSendEvent = handlingSendEvent;
}

- (void)sendEvent:(NSEvent*)event {
  CefScopedSendingEvent sendingEventScoper;
  [super sendEvent:event];
}

// -[NSApplication terminate:] runs applicationWillTerminate: (engine shutdown -> CefShutdown) and exits.
// It must never happen inside a Chromium callback (e.g. a page message handler that quits), so defer it
// to a clean run-loop turn.
- (void)terminate:(id)sender {
  static BOOL deferred = NO;
  if (!deferred && _handlingSendEvent == NO && [NSThread isMainThread]) {
    deferred = YES;
    dispatch_async(dispatch_get_main_queue(), ^{
      [super terminate:sender];
      deferred = NO;  // termination was cancelled (applicationShouldTerminate: returned NO)
    });
    return;
  }
  [super terminate:sender];
}

@end
