// A page's context menu (Sources/DewEngine/Internal/DewContextMenuPresent.h): shown in a page that is in a window,
// reported dismissed for one that isn't. AppKit throws for a menu in a view without a window: the crashes on the test
// Mac, a right-click sent over DevTools to a background page.
#import <XCTest/XCTest.h>

#import "DewContextMenuPresent.h"

/// Records the pop-up instead of showing it (no menu on screen in a unit test); can pick an item meanwhile, as the person
/// would during the menu's tracking.
@interface DewRecordingMenu : NSMenu
@property(nonatomic) NSInteger shown;
@property(nonatomic, nullable) NSView* shownIn;
@property(nonatomic, nullable) NSMenuItem* pickWhileShown;
@end

@implementation DewRecordingMenu
- (BOOL)popUpMenuPositioningItem:(NSMenuItem*)item atLocation:(NSPoint)location inView:(NSView*)view {
  ++_shown;
  _shownIn = view;
  NSMenuItem* pick = _pickWhileShown;
  if (pick) {
    [(DewContextMenuTarget*)pick.target pick:pick];
  }
  return _pickWhileShown != nil;
}
@end

@interface ContextMenuPresentTests : XCTestCase
@end

@implementation ContextMenuPresentTests {
  NSMutableArray<NSString*>* _outcomes;
}

- (void)setUp {
  _outcomes = [NSMutableArray array];
}

- (DewContextMenuTarget*)target {
  NSMutableArray<NSString*>* outcomes = _outcomes;
  return [[DewContextMenuTarget alloc] initWithPick:^(int command) {
    [outcomes addObject:[NSString stringWithFormat:@"continue %d", command]];
  } cancel:^{
    [outcomes addObject:@"cancel"];
  }];
}

- (DewRecordingMenu*)menuFor:(DewContextMenuTarget*)target {
  DewRecordingMenu* menu = [[DewRecordingMenu alloc] initWithTitle:@""];
  NSMenuItem* item = [[NSMenuItem alloc] initWithTitle:@"Copy Link Address" action:@selector(pick:) keyEquivalent:@""];
  item.target = target;
  item.tag = 50;
  [menu addItem:item];
  return menu;
}

// The crash: a background page (its view in no window) gets a right-click.
- (void)testAPageInNoWindowGetsADismissedMenuNotACrash {
  DewContextMenuTarget* target = [self target];
  DewRecordingMenu* menu = [self menuFor:target];
  NSView* page = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 800, 600)];
  XCTAssertNil(page.window);
  XCTAssertFalse(DewShowContextMenu(menu, NSMakePoint(40, 40), page, target));
  XCTAssertEqual(menu.shown, 0, "never asked AppKit to show it");
  XCTAssertEqualObjects(_outcomes, @[ @"cancel" ], "Chromium's callback completed, as for a menu closed with Escape");
  XCTAssertTrue(target.done);
  [target finish];
  XCTAssertEqual(_outcomes.count, 1u, "reported once");
}

// What crashed: AppKit's assertion for a menu in a view without a window (it throws before anything is shown).
- (void)testAppKitThrowsForAMenuInAViewWithoutAWindow {
  NSMenu* menu = [[NSMenu alloc] initWithTitle:@""];
  [menu addItemWithTitle:@"Copy" action:nil keyEquivalent:@""];
  NSView* page = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 800, 600)];
  XCTAssertThrows([menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(40, 40) inView:page]);
}

// A page that left its window between the right-click and the menu (its tab closed, its mini-window closed).
- (void)testAPageThatLeftItsWindowGetsADismissedMenu {
  NSWindow* window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 800, 600) styleMask:NSWindowStyleMaskTitled
                                                   backing:NSBackingStoreBuffered defer:YES];
  window.releasedWhenClosed = NO;
  NSView* page = [[NSView alloc] initWithFrame:window.contentView.bounds];
  [window.contentView addSubview:page];
  DewContextMenuTarget* target = [self target];
  DewRecordingMenu* menu = [self menuFor:target];
  [page removeFromSuperview];
  XCTAssertFalse(DewShowContextMenu(menu, NSMakePoint(40, 40), page, target));
  XCTAssertEqual(menu.shown, 0);
  XCTAssertEqualObjects(_outcomes, @[ @"cancel" ]);
  XCTAssertFalse(DewShowContextMenu([self menuFor:[self target]], NSMakePoint(40, 40), nil, [self target]), "no view at all");
}

// Unchanged for a page in a window: the menu is shown in its view, then the pick or the dismissal goes to Chromium.
- (void)testAPageInAWindowStillShowsItsMenu {
  NSWindow* window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 800, 600) styleMask:NSWindowStyleMaskTitled
                                                   backing:NSBackingStoreBuffered defer:YES];
  window.releasedWhenClosed = NO;
  NSView* page = [[NSView alloc] initWithFrame:window.contentView.bounds];
  [window.contentView addSubview:page];

  DewContextMenuTarget* dismissed = [self target];
  DewRecordingMenu* menu = [self menuFor:dismissed];
  XCTAssertTrue(DewShowContextMenu(menu, NSMakePoint(40, 40), page, dismissed));
  XCTAssertEqual(menu.shown, 1);
  XCTAssertEqual(menu.shownIn, page);
  XCTAssertEqualObjects(_outcomes, @[ @"cancel" ], "closed without a pick");

  [_outcomes removeAllObjects];
  DewContextMenuTarget* picked = [self target];
  DewRecordingMenu* second = [self menuFor:picked];
  second.pickWhileShown = second.itemArray.firstObject;
  XCTAssertTrue(DewShowContextMenu(second, NSMakePoint(40, 40), page, picked));
  XCTAssertEqualObjects(_outcomes, @[ @"continue 50" ], "the picked command, and no cancel after it");
}

@end
