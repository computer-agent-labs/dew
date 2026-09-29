import XCTest
@testable import DewCore

@MainActor
final class OnboardingModelTests: XCTestCase {
  func testPagesDropAccountPersonaAndPaywall() {
    XCTAssertEqual(OnboardingPage.allCases, [.account, .colorScheme, .preferences, .migrate, .defaultBrowser, .done])
    XCTAssertTrue(OnboardingPage.account.skippable)
    XCTAssertEqual(OnboardingPage.account.skipText(defaultBrowserName: nil, dewIsDefault: false), "Skip for now")
    XCTAssertEqual(OnboardingPage.account.overrideButtonText, "Sign in")
    XCTAssertEqual(OnboardingPage.migrate.title, "Bring it all over")
    XCTAssertTrue(OnboardingPage.defaultBrowser.largeStyle)
    XCTAssertTrue(OnboardingPage.defaultBrowser.skippable)
    XCTAssertFalse(OnboardingPage.migrate.skippable)
  }

  func testButtonTitles() {
    XCTAssertEqual(OnboardingModel().nextText, "Sign in", "the optional account page comes first")
    let model = OnboardingModel(pages: OnboardingPage.allCases.filter { $0 != .account })
    XCTAssertEqual(model.nextText, "Continue")
    model.skip(); model.skip(); model.skip()
    XCTAssertEqual(model.page, .defaultBrowser)
    XCTAssertEqual(model.nextText, "Make Dew my default")
    model.skip()
    XCTAssertEqual(model.nextText, "Let’s go")
    let short = OnboardingModel(pages: [.colorScheme, .preferences, .done])
    short.skip()
    XCTAssertEqual(short.nextText, "Done", "the page before the last says Done unless overridden")

    XCTAssertEqual(OnboardingPage.defaultBrowser.skipText(defaultBrowserName: "Google Chrome", dewIsDefault: false), "Keep using Google Chrome")
    XCTAssertEqual(OnboardingPage.defaultBrowser.skipText(defaultBrowserName: nil, dewIsDefault: true), "Continue")
  }

  func testNavigationAndGates() async {
    let model = OnboardingModel(pages: OnboardingPage.allCases.filter { $0 != .account })
    var allowed = false
    model.canLeave = { _ in allowed }
    model.previous()
    XCTAssertEqual(model.index, 0)
    XCTAssertFalse(model.showsBackButton)

    await model.next()
    XCTAssertEqual(model.index, 0, "a failed gate keeps the page")
    allowed = true
    model.enableNavigation = false
    await model.next()
    XCTAssertEqual(model.index, 1)
    XCTAssertTrue(model.enableNavigation, "navigation is re-enabled on every page")
    XCTAssertFalse(model.isBack)

    model.previous()
    XCTAssertEqual(model.index, 0)
    XCTAssertTrue(model.isBack)
    XCTAssertEqual(model.progressWidth(), 8)
    model.skip(); model.skip()
    XCTAssertEqual(model.progressWidth(), 2 * 7 + 3 * 8)
  }

  func testCompletesOnce() {
    let model = OnboardingModel(pages: [.colorScheme, .done])
    var completions = 0
    model.onComplete = { completions += 1 }
    model.skip()
    XCTAssertTrue(model.isLastPage)
    XCTAssertFalse(model.completed)
    model.skip()
    model.skip()
    model.complete()
    XCTAssertTrue(model.completed)
    XCTAssertEqual(completions, 1)
  }

  func testStateStore() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("onboarding-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = OnboardingStateStore(userDataDirectory: directory)
    XCTAssertTrue(store.shouldPresent(arguments: ["Dew"]))
    XCTAssertFalse(store.shouldPresent(arguments: ["Dew", "--e2e"]))
    XCTAssertFalse(store.shouldPresent(arguments: ["Dew", "--skip-onboarding"]))
    store.markCompleted(at: Date(timeIntervalSince1970: 100))
    XCTAssertEqual(store.load(), OnboardingStateStore.State(completed: true, completedAt: Date(timeIntervalSince1970: 100)))
    XCTAssertFalse(store.shouldPresent(arguments: ["Dew"]))
  }
}
