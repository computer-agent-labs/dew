// A touch display's fingers on a page (Sources/DewEngine/Internal/DewTouchInput.h): the recognizer itself, fed stand-in
// touches the way AppKit delivers them, and what it hands the engine. AppKit applies a recognizer's state only while it
// delivers touches itself, so the state it asks for is read from `requestedState`.
#import <XCTest/XCTest.h>

#import "DewTouchInput.h"

@interface DewFakeTouch : NSTouch
- (instancetype)initWithFinger:(NSInteger)finger phase:(NSTouchPhase)phase at:(NSPoint)point type:(NSTouchType)type;
@end

@implementation DewFakeTouch {
  NSNumber* _finger;
  NSTouchPhase _phase;
  NSPoint _point;
  NSTouchType _type;
}

- (instancetype)initWithFinger:(NSInteger)finger phase:(NSTouchPhase)phase at:(NSPoint)point type:(NSTouchType)type {
  if ((self = [super init])) {
    _finger = @(finger);
    _phase = phase;
    _point = point;
    _type = type;
  }
  return self;
}

- (id<NSObject, NSCopying>)identity {
  return _finger;
}

- (NSTouchPhase)phase {
  return _phase;
}

- (NSTouchType)type {
  return _type;
}

- (NSPoint)locationInView:(NSView*)view {
  return _point;
}
@end

@interface DewFakeTouchEvent : NSEvent
@property(nonatomic, copy) NSSet<NSTouch*>* fakeTouches;
@property(nonatomic) NSEventModifierFlags fakeModifiers;
@end

@implementation DewFakeTouchEvent
- (NSSet<NSTouch*>*)touchesMatchingPhase:(NSTouchPhase)phase inView:(NSView*)view {
  return [_fakeTouches objectsPassingTest:^BOOL(NSTouch* t, BOOL*) {
    return (t.phase & phase) != 0;
  }];
}

- (NSEventModifierFlags)modifierFlags {
  return _fakeModifiers;
}
@end

@interface TouchInputTests : XCTestCase
@end

@implementation TouchInputTests {
  NSMutableArray<NSString*>* _sent;
  NSInteger _sequences;
  NSView* _view;
  DewPageTouchRecognizer* _recognizer;
}

- (void)setUp {
  _sent = [NSMutableArray array];
  _sequences = 0;
  NSMutableArray<NSString*>* sent = _sent;
  __block NSInteger* sequences = &_sequences;
  _recognizer = [[DewPageTouchRecognizer alloc]
       initWithSend:^(DewTouchContact c, NSEventModifierFlags modifiers) {
         static NSString* const names[] = {@"down", @"move", @"up", @"cancel"};
         NSString* line = [NSString stringWithFormat:@"%@ %d %g,%g", names[c.phase], c.contact, c.point.x, c.point.y];
         if (modifiers & NSEventModifierFlagShift) {
           line = [line stringByAppendingString:@" shift"];
         }
         [sent addObject:line];
       }
      sequenceBegan:^{
        ++*sequences;
        [sent addObject:@"sequence"];
      }];
  _view = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 400, 300)];
  [_view addGestureRecognizer:_recognizer];
}

- (DewFakeTouch*)finger:(NSInteger)finger phase:(NSTouchPhase)phase x:(CGFloat)x y:(CGFloat)y {
  return [[DewFakeTouch alloc] initWithFinger:finger phase:phase at:NSMakePoint(x, y) type:NSTouchTypeDirect];
}

- (DewFakeTouchEvent*)event:(NSArray<NSTouch*>*)touches {
  DewFakeTouchEvent* e = [[DewFakeTouchEvent alloc] init];
  e.fakeTouches = [NSSet setWithArray:touches];
  return e;
}

- (void)testATapClaimsTheSequenceAndSendsOneFingerDownAndUp {
  [_recognizer touchesBeganWithEvent:[self event:@[ [self finger:7 phase:NSTouchPhaseBegan x:10 y:20] ]]];
  XCTAssertEqual(_recognizer.requestedState, NSGestureRecognizerStateBegan, @"claimed as the finger goes down");
  XCTAssertEqual(_recognizer.activeContacts, 1u);
  [_recognizer touchesEndedWithEvent:[self event:@[ [self finger:7 phase:NSTouchPhaseEnded x:11 y:21] ]]];
  XCTAssertEqualObjects(_sent, (@[ @"sequence", @"down 0 10,20", @"up 0 11,21" ]), @"the page focuses before the press");
  XCTAssertEqual(_recognizer.requestedState, NSGestureRecognizerStateEnded);
  XCTAssertEqual(_recognizer.activeContacts, 0u);
}

- (void)testFingersKeepTheirContactAndANewOneTakesTheLowestFree {
  [_recognizer touchesBeganWithEvent:[self event:@[ [self finger:100 phase:NSTouchPhaseBegan x:0 y:0] ]]];
  [_recognizer touchesBeganWithEvent:[self event:@[
    [self finger:100 phase:NSTouchPhaseStationary x:0 y:0], [self finger:200 phase:NSTouchPhaseBegan x:50 y:50]
  ]]];
  XCTAssertEqual(_recognizer.requestedState, NSGestureRecognizerStateChanged, @"a second finger joins the sequence");
  [_recognizer touchesMovedWithEvent:[self event:@[
    [self finger:100 phase:NSTouchPhaseMoved x:1 y:1], [self finger:200 phase:NSTouchPhaseStationary x:50 y:50]
  ]]];
  [_recognizer touchesEndedWithEvent:[self event:@[
    [self finger:100 phase:NSTouchPhaseEnded x:2 y:2], [self finger:200 phase:NSTouchPhaseStationary x:50 y:50]
  ]]];
  XCTAssertEqual(_recognizer.requestedState, NSGestureRecognizerStateChanged, @"one finger still down: not ended");
  [_recognizer touchesBeganWithEvent:[self event:@[ [self finger:300 phase:NSTouchPhaseBegan x:9 y:9] ]]];
  XCTAssertEqualObjects(_sent, (@[
                          @"sequence", @"down 0 0,0", @"down 1 50,50", @"move 0 1,1", @"up 0 2,2", @"down 0 9,9"
                        ]),
                        @"one sequence; a stationary finger sends nothing; the freed contact 0 is reused");
  XCTAssertEqual(_sequences, 1);
}

- (void)testIndirectTouchesAndASeventeenthFingerAreIgnored {
  [_recognizer touchesBeganWithEvent:[self event:@[ [[DewFakeTouch alloc] initWithFinger:1
                                                                                     phase:NSTouchPhaseBegan
                                                                                        at:NSZeroPoint
                                                                                      type:NSTouchTypeIndirect] ]]];
  XCTAssertEqualObjects(_sent, @[], @"a trackpad's touch isn't the page's");
  XCTAssertEqual(_recognizer.requestedState, NSGestureRecognizerStatePossible);
  NSMutableArray<NSTouch*>* many = [NSMutableArray array];
  for (NSInteger i = 0; i < 17; ++i) {
    [many addObject:[self finger:i phase:NSTouchPhaseBegan x:i y:0]];
  }
  [_recognizer touchesBeganWithEvent:[self event:many]];
  XCTAssertEqual(_recognizer.activeContacts, kDewMaxTouchContacts, @"the engine tracks 16");
}

- (void)testCancellingEndsEveryFingerAtItsLastPoint {
  [_recognizer touchesBeganWithEvent:[self event:@[ [self finger:1 phase:NSTouchPhaseBegan x:5 y:5] ]]];
  [_recognizer touchesBeganWithEvent:[self event:@[ [self finger:2 phase:NSTouchPhaseBegan x:8 y:8] ]]];
  [_recognizer touchesMovedWithEvent:[self event:@[ [self finger:2 phase:NSTouchPhaseMoved x:30 y:40] ]]];
  [_sent removeAllObjects];
  [_recognizer cancelTouches];  // the page hid
  NSArray<NSString*>* cancels = @[ @"cancel 0 5,5", @"cancel 1 30,40" ];
  XCTAssertEqualObjects([_sent sortedArrayUsingSelector:@selector(compare:)], cancels);
  XCTAssertEqual(_recognizer.activeContacts, 0u);
  [_sent removeAllObjects];
  [_recognizer cancelTouches];
  XCTAssertEqualObjects(_sent, @[], @"nothing down: nothing to cancel");

  // AppKit applies a state only while it delivers touches, so it holds the sequence until those fingers lift; the
  // recognizer ends it then, or AppKit would keep it going with no finger down.
  XCTAssertEqual(_recognizer.requestedState, NSGestureRecognizerStateChanged, @"nothing AppKit would apply asked for");
  [_recognizer touchesMovedWithEvent:[self event:@[ [self finger:2 phase:NSTouchPhaseMoved x:31 y:41] ]]];
  [_recognizer touchesEndedWithEvent:[self event:@[
    [self finger:1 phase:NSTouchPhaseEnded x:5 y:5], [self finger:2 phase:NSTouchPhaseStationary x:31 y:41]
  ]]];
  XCTAssertEqual(_recognizer.requestedState, NSGestureRecognizerStateChanged, @"a cancelled finger still down");
  [_recognizer touchesEndedWithEvent:[self event:@[ [self finger:2 phase:NSTouchPhaseEnded x:31 y:41] ]]];
  XCTAssertEqual(_recognizer.requestedState, NSGestureRecognizerStateCancelled, @"the last one up ends the sequence");
  XCTAssertEqualObjects(_sent, @[], @"cancelled fingers send nothing more");

  // A new finger while AppKit still holds a cancelled sequence carries it on, and ends it as usual.
  [_recognizer reset];
  [_recognizer touchesBeganWithEvent:[self event:@[ [self finger:5 phase:NSTouchPhaseBegan x:0 y:0] ]]];
  [_recognizer cancelTouches];
  [_recognizer touchesBeganWithEvent:[self event:@[
    [self finger:5 phase:NSTouchPhaseStationary x:0 y:0], [self finger:6 phase:NSTouchPhaseBegan x:7 y:7]
  ]]];
  XCTAssertEqual(_recognizer.requestedState, NSGestureRecognizerStateChanged, @"AppKit's sequence goes on");
  [_recognizer touchesEndedWithEvent:[self event:@[
    [self finger:5 phase:NSTouchPhaseEnded x:0 y:0], [self finger:6 phase:NSTouchPhaseEnded x:7 y:7]
  ]]];
  XCTAssertEqual(_recognizer.requestedState, NSGestureRecognizerStateEnded);

  // AppKit resetting the recognizer with a finger it no longer reports (another recognizer took over).
  [_recognizer touchesBeganWithEvent:[self event:@[ [self finger:3 phase:NSTouchPhaseBegan x:1 y:2] ]]];
  [_sent removeAllObjects];
  [_recognizer reset];
  XCTAssertEqualObjects(_sent, @[ @"cancel 0 1,2" ]);
  XCTAssertEqual(_recognizer.requestedState, NSGestureRecognizerStatePossible);
}

- (void)testAppKitCancellingTheTouchesCancelsThemInThePage {
  DewFakeTouchEvent* down = [self event:@[ [self finger:4 phase:NSTouchPhaseBegan x:3 y:3] ]];
  down.fakeModifiers = NSEventModifierFlagShift;
  [_recognizer touchesBeganWithEvent:down];
  [_recognizer touchesCancelledWithEvent:[self event:@[ [self finger:4 phase:NSTouchPhaseCancelled x:3 y:4] ]]];
  XCTAssertEqualObjects(_sent, (@[ @"sequence", @"down 0 3,3 shift", @"cancel 0 3,4" ]));
  XCTAssertEqual(_recognizer.requestedState, NSGestureRecognizerStateCancelled);
}

- (void)testAMouseIsNeverTheRecognizers {
  NSEvent* click = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown
                                      location:NSMakePoint(10, 10)
                                 modifierFlags:0
                                     timestamp:0
                                  windowNumber:0
                                       context:nil
                                   eventNumber:0
                                    clickCount:1
                                      pressure:1];
  [_recognizer mouseDown:click];
  XCTAssertEqual(_recognizer.requestedState, NSGestureRecognizerStateFailed, @"the page keeps its own mouse handling");
  XCTAssertEqualObjects(_sent, @[]);
}
@end
