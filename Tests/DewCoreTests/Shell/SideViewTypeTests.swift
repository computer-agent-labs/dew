import XCTest
@testable import DewCore

/// `SideViewType` tests: sizes (`maxFraction`), raw value and equality.
@MainActor
final class SideViewTypeTests: ShellTestCase {
  // MARK: - UserDefaults persistence (read side)

  func testSideViewTypeIsRestoredFromUserDefaults() {
    testDefaults.set(SideViewType.assistant.rawValue, forKey: "sideViewType")
    let state = RightPanelState(defaults: testDefaults, scheduler: scheduler)
    XCTAssertEqual(state.sideViewType, .assistant)
  }

  func testSideViewTypeDefaultsToHome_whenNoSavedValue() {
    let state = RightPanelState(defaults: testDefaults, scheduler: scheduler)
    XCTAssertEqual(state.sideViewType, .home)
  }

  // MARK: - New

  func testRawValueRoundTripAndUnknownFallsBackToHome() {
    for type in SideViewType.allCases {
      XCTAssertEqual(SideViewType(rawValue: type.rawValue), type)
    }
    XCTAssertEqual(SideViewType.modal(.other(screenName: "x")).rawValue, "modal")
    XCTAssertEqual(SideViewType(rawValue: "modal"), .home)
    XCTAssertEqual(SideViewType(rawValue: "garbage"), .home)
    XCTAssertEqual(SideViewType(rawValue: "tagsManager"), .home, "Tagged pages, saved before tags became shelves")
    XCTAssertEqual(SideViewType(rawValue: "todoList"), .home, "Reminders, saved before they went")
  }

  func testAllCasesOrderMatchesOldApp() {
    XCTAssertEqual(
      SideViewType.allCases,
      [.home, .sideWebView, .assistant, .cheatSheet, .extensions, .downloadManager, .agents],
      "the older ones, then the newer ones"
    )
  }

  func testModalEqualityComparesPayload() {
    let popupA = SideViewType.modal(.extensionPopup(extensionID: "a"))
    let popupB = SideViewType.modal(.extensionPopup(extensionID: "b"))
    XCTAssertEqual(popupA, .modal(.extensionPopup(extensionID: "a")))
    XCTAssertNotEqual(popupA, popupB)
    XCTAssertNotEqual(popupA, .extensions)
    XCTAssertTrue(popupA.isModal)
    XCTAssertFalse(SideViewType.extensions.isModal)
    XCTAssertEqual(Set([popupA, popupB, popupA, .home]).count, 3)
  }
}
