import DewCore
import XCTest

/// Dew's notification centre delegate shares the centre with Chromium's (patch 0038): who gets a response, and which of
/// Chromium's delegates is current while its notification service restarts.
final class NotificationCenterSharingTests: XCTestCase {
  func testResponsesGoToWhoeverPostedTheNotification() {
    let rows: [([AnyHashable: Any], NotificationCenterSharing.Owner, String)] = [
      // Chromium's (`GetMacNotificationUserInfo`): its id, profile and origin.
      (["notificationId": "p#https://example.org#3", "notificationProfileId": "Default",
        "notificationOrigin": "https://example.org"], .sites, "a site's"),
      // Dew's own: Dew Agent's question, an agent's question, an agent's permission notice.
      (["dewAgentChat": "6F1C"], .dew, "Dew Agent's"),
      (["tab": "6F1C"], .dew, "an agent's question"),
      (["dewAgentPermission": true], .dew, "an agent's permission notice"),
      // One of Dew's without the `dew.` prefix or any user info still stays with Dew.
      ([:], .dew, "no user info"),
      (["notificationId": 3], .dew, "an id that isn't Chromium's string"),
    ]
    for (userInfo, owner, label) in rows {
      XCTAssertEqual(NotificationCenterSharing.owner(ofUserInfo: userInfo), owner, label)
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
