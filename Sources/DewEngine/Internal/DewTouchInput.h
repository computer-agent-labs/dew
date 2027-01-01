// Touches on a page from a touch display (a finger on the screen). AppKit gives a direct touch only to gesture
// recognizers, never to a view's responder methods, and Chromium's page view has none: it would get only AppKit's
// generic emulation (a tap as a click, a drag as a mouse drag that selects text). This recognizer, on the page's host
// view, claims each touch sequence and hands every finger to the engine (DewBrowser -sendTouchContact:, which calls
// CefBrowserHost::SendTouchEvent), so Chromium runs its own touch gesture recognition: scrolling with fling, pinch zoom,
// long press, taps, and DOM touch and pointer events.
//
// AppKit only, no CEF, so Tests/DewEngineTests can run it. It defines a class: import it from one file per binary
// (DewBrowser.mm in the engine).
#pragma once

#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, DewTouchContactPhase) {
  DewTouchContactPressed,
  DewTouchContactMoved,
  DewTouchContactReleased,
  DewTouchContactCancelled,
};

/// One finger's change, for the engine.
typedef struct {
  int contact;                 // stable from pressed to released or cancelled; the lowest free number, 0 to 15
  NSPoint point;               // in the recognizer's view
  DewTouchContactPhase phase;
} DewTouchContact;

/// The engine tracks at most this many fingers at once (CefTouchEvent's limit); more are ignored.
static const NSUInteger kDewMaxTouchContacts = 16;

@interface DewPageTouchRecognizer : NSGestureRecognizer
/// `send` gets every finger's change, in order. `sequenceBegan` runs as the first finger of a sequence goes down, before
/// its press is sent (the page takes the keyboard focus then, as for a click).
- (instancetype)initWithSend:(void (^)(DewTouchContact contact, NSEventModifierFlags modifiers))send
               sequenceBegan:(void (^)(void))sequenceBegan;
/// Ends every finger still down, as cancelled: the page hid, left its window or closed, so no finger stays down in the
/// engine. The sequence ends, cancelled, once those fingers lift.
- (void)cancelTouches;
/// Fingers down now.
@property(nonatomic, readonly) NSUInteger activeContacts;
/// The state this recognizer last asked AppKit for. AppKit applies a state only while it is delivering touches to the
/// recognizer itself, so tests read this.
@property(nonatomic, readonly) NSGestureRecognizerState requestedState;
@end

@implementation DewPageTouchRecognizer {
  void (^_send)(DewTouchContact, NSEventModifierFlags);
  void (^_sequenceBegan)(void);
  NSMutableDictionary<id<NSCopying>, NSNumber*>* _contacts;  // a finger's identity → its contact number
  NSMutableDictionary<NSNumber*, NSValue*>* _lastPoints;     // a contact number → where its finger last was
  BOOL _endOwed;  // fingers cancelled outside AppKit's delivery: AppKit still holds the sequence until they lift
}

- (instancetype)initWithSend:(void (^)(DewTouchContact, NSEventModifierFlags))send
               sequenceBegan:(void (^)(void))sequenceBegan {
  if ((self = [super initWithTarget:nil action:nil])) {
    _send = [send copy];
    _sequenceBegan = [sequenceBegan copy];
    _contacts = [NSMutableDictionary dictionary];
    _lastPoints = [NSMutableDictionary dictionary];
    _requestedState = NSGestureRecognizerStatePossible;
    self.allowedTouchTypes = NSTouchTypeMaskDirect;  // the default from macOS 27 on; 0 before
  }
  return self;
}

- (NSUInteger)activeContacts {
  return _contacts.count;
}

- (void)request:(NSGestureRecognizerState)state {
  _requestedState = state;
  self.state = state;
}

// A physical mouse or trackpad is never this recognizer's: it fails at once, so the page's own mouse handling is as
// before.
- (void)mouseDown:(NSEvent*)event {
  [self request:NSGestureRecognizerStateFailed];
}

- (void)rightMouseDown:(NSEvent*)event {
  [self request:NSGestureRecognizerStateFailed];
}

- (void)otherMouseDown:(NSEvent*)event {
  [self request:NSGestureRecognizerStateFailed];
}

- (int)freeContact {
  NSSet<NSNumber*>* taken = [NSSet setWithArray:_contacts.allValues];
  for (int n = 0; n < (int)kDewMaxTouchContacts; ++n) {
    if (![taken containsObject:@(n)]) {
      return n;
    }
  }
  return -1;
}

- (void)send:(int)contact touch:(NSTouch*)touch phase:(DewTouchContactPhase)phase event:(NSEvent*)event {
  DewTouchContact c;
  c.contact = contact;
  c.point = [touch locationInView:self.view];
  c.phase = phase;
  if (phase == DewTouchContactPressed || phase == DewTouchContactMoved) {
    _lastPoints[@(contact)] = [NSValue valueWithPoint:c.point];
  } else {
    [_lastPoints removeObjectForKey:@(contact)];
  }
  _send(c, event.modifierFlags);
}

- (void)touchesBeganWithEvent:(NSEvent*)event {
  const BOOL first = _contacts.count == 0;
  BOOL claimed = NO;
  for (NSTouch* touch in [event touchesMatchingPhase:NSTouchPhaseBegan inView:self.view]) {
    if (touch.type != NSTouchTypeDirect || _contacts[touch.identity]) {
      continue;
    }
    const int contact = [self freeContact];
    if (contact < 0) {
      continue;
    }
    if (first && !claimed) {
      _sequenceBegan();
    }
    claimed = YES;
    _contacts[touch.identity] = @(contact);
    [self send:contact touch:touch phase:DewTouchContactPressed event:event];
  }
  if (claimed) {
    // Claiming the sequence as its first finger goes down: AppKit then emulates no mouse for it. After a cancel AppKit
    // still holds the old sequence, so a new finger carries it on.
    [self request:first && !_endOwed ? NSGestureRecognizerStateBegan : NSGestureRecognizerStateChanged];
    _endOwed = NO;
  }
}

- (void)touchesMovedWithEvent:(NSEvent*)event {
  BOOL moved = NO;
  for (NSTouch* touch in [event touchesMatchingPhase:NSTouchPhaseMoved inView:self.view]) {
    NSNumber* contact = _contacts[touch.identity];
    if (!contact) {
      continue;
    }
    moved = YES;
    [self send:contact.intValue touch:touch phase:DewTouchContactMoved event:event];
  }
  if (moved) {
    [self request:NSGestureRecognizerStateChanged];
  }
}

- (void)endTouches:(NSEvent*)event matching:(NSTouchPhase)matching phase:(DewTouchContactPhase)phase {
  BOOL ended = NO;
  for (NSTouch* touch in [event touchesMatchingPhase:matching inView:self.view]) {
    NSNumber* contact = _contacts[touch.identity];
    if (!contact) {
      continue;
    }
    ended = YES;
    [_contacts removeObjectForKey:touch.identity];
    [self send:contact.intValue touch:touch phase:phase event:event];
  }
  if (!ended) {
    // The last of the fingers cancelled outside AppKit's delivery lifting: the sequence ends now, as AppKit applies a
    // state only here.
    if (_endOwed && _contacts.count == 0 && [event touchesMatchingPhase:NSTouchPhaseTouching inView:self.view].count == 0) {
      _endOwed = NO;
      [self request:NSGestureRecognizerStateCancelled];
    }
    return;
  }
  if (_contacts.count) {
    [self request:NSGestureRecognizerStateChanged];
  } else {
    [self request:phase == DewTouchContactCancelled ? NSGestureRecognizerStateCancelled : NSGestureRecognizerStateEnded];
  }
}

- (void)touchesEndedWithEvent:(NSEvent*)event {
  [self endTouches:event matching:NSTouchPhaseEnded phase:DewTouchContactReleased];
}

- (void)touchesCancelledWithEvent:(NSEvent*)event {
  [self endTouches:event matching:NSTouchPhaseCancelled phase:DewTouchContactCancelled];
}

/// Cancels every finger still down, at the point it was last seen.
- (void)cancelRemaining {
  NSDictionary<id<NSCopying>, NSNumber*>* left = [_contacts copy];
  NSDictionary<NSNumber*, NSValue*>* points = [_lastPoints copy];
  [_contacts removeAllObjects];
  [_lastPoints removeAllObjects];
  for (NSNumber* contact in [left.allValues sortedArrayUsingSelector:@selector(compare:)]) {
    DewTouchContact c;
    c.contact = contact.intValue;
    c.point = points[contact].pointValue;
    c.phase = DewTouchContactCancelled;
    _send(c, 0);
  }
}

- (void)cancelTouches {
  // The page hid, moved window or closed: never while AppKit delivers touches, so a state asked for here wouldn't
  // apply. The sequence is cancelled once its fingers lift.
  if (_contacts.count) {
    _endOwed = YES;
  }
  [self cancelRemaining];
}

// AppKit resets a recognizer after its sequence ends, fails or is cancelled, and when another recognizer takes over: a
// finger it no longer reports is cancelled, never left down.
- (void)reset {
  [self cancelRemaining];
  _endOwed = NO;
  _requestedState = NSGestureRecognizerStatePossible;
  [super reset];
}
@end

NS_ASSUME_NONNULL_END
