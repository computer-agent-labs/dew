import DewCore
import XCTest

/// Dew's notification centre delegate shares the centre with Chromium's (patch 0038): who gets a response, and which of
/// Chromium's delegates is current while its notification service restarts.
final class NotificationCenterSharingTests: XCTestCase {
  func testResponsesGoToWhoeverPostedTheNotification() {
    let rows: [(String, NotificationCenterSharing.Owner)] = [
      ("dew.ask-human.6F1C", .dew),
      ("dew.agent-ask.6F1C", .dew),
      ("dew.agent-permission.6F1C", .dew),
      ("r|Default|n#https://example.org#p#3", .sites),  // Chromium's (DeriveMacNotificationId)
      ("i|Profile 2|y#https://example.org#7", .sites),
      ("dewdrop", .sites),
      ("", .sites),
    ]
    for (identifier, owner) in rows {
      XCTAssertEqual(NotificationCenterSharing.owner(ofRequest: identifier), owner, identifier)
    }
  }

  func testARestartedServiceKeepsItsDelegateWhenTheOldOneLeavesLate() {
    let sharing = NotificationCenterSharing()
    let old = NSObject(), new = NSObject()
    sharing.add(old)
    sharing.add(new)
    sharing.remove(old)
    XCTAssertTrue(sharing.chromiumDelegate === new, "the old service's teardown doesn't drop the new one's delegate")
    sharing.remove(new)
    XCTAssertNil(sharing.chromiumDelegate)
  }

  func testAReleasedDelegateIsNotKept() {
    let sharing = NotificationCenterSharing()
    autoreleasepool {
      let delegate = NSObject()
      sharing.add(delegate)
      XCTAssertNotNil(sharing.chromiumDelegate)
    }
    XCTAssertNil(sharing.chromiumDelegate, "Chromium owns its delegate; a service gone without saying so leaves none")
  }
}
