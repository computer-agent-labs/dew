import XCTest
@testable import DewCore

/// A default's silent install (uBlock Origin Lite with the manifest Dew expects; a password manager with none) against
/// the import's fake store, whose check is Chrome's: an install goes through when the store's current version asks for
/// nothing beyond the manifest given (a manifest here is its permission lines, comma separated).
@MainActor
final class DefaultExtensionInstallerTests: XCTestCase {
  private typealias FakeStore = ImportExtensionInstallerTests.FakeStore
  private let id = UBlockOriginLite.id
  private let expected = "Block content,Read and change all your data"

  private func blocker(_ store: FakeStore, asked: @escaping ([String]) -> Void = { _ in }, allow: Bool? = false) -> DefaultExtensionInstaller {
    let installer = DefaultExtensionInstaller(id: id, name: UBlockOriginLite.name, store: store, expectedManifest: expected)
    installer.askApproval = { lines in
      asked(lines)
      return allow
    }
    return installer
  }

  func testInstallsWithTheExpectedCopyAndAsksOnlyForMore() async {
    // The store's version asks for what Dew expects: in with Dew's copy, nothing fetched, nothing asked.
    let store = FakeStore()
    store.current = [id: expected]
    var asked: [[String]] = []
    let quiet = blocker(store, asked: { asked.append($0) })
    let state1 = await quiet.install()
    XCTAssertEqual(state1, .installed)
    XCTAssertEqual(store.calls, ["install \(id) \(expected)"])
    XCTAssertEqual(asked, [])
    // In already (the next launch): nothing installs again.
    let state2 = await quiet.install()
    XCTAssertEqual(state2, .installed)
    XCTAssertEqual(store.calls.count, 1)

    // A version asking for more: Chrome refuses Dew's copy, the prompt names what's new; Don't allow leaves it out.
    let more = FakeStore()
    more.current = [id: expected + ",Read your browsing history"]
    let denied = await blocker(more, asked: { asked.append($0) }).install()
    XCTAssertEqual(denied, .declined)
    XCTAssertEqual(asked, [["Read your browsing history"]])
    XCTAssertEqual(more.calls, ["install \(id) \(expected)", "fetch \(id)"], "no install after Don't allow")
    XCTAssertEqual(more.installed, [])

    // Allow installs the store's current version.
    // Closed with no answer (Esc, another modal): not a no; it failed, and a later try asks again.
    let unanswered = blocker(more)
    unanswered.askApproval = { _ in nil }
    let closed = await unanswered.install()
    XCTAssertEqual(closed, .failed("asked, no answer"))
    XCTAssertEqual(more.installed, [])

    let allowed = await blocker(more, allow: true).install()
    XCTAssertEqual(allowed, .installed)
    XCTAssertEqual(more.calls.last, "install \(id) \(expected),Read your browsing history")
    XCTAssertEqual(more.installed, [id])

    // A password manager (no manifest Dew expects): the pick is the consent, the store's current version installs, no
    // prompt.
    let pm = "nngceckbapebfimnlniiiahkandclblb"
    let pmStore = FakeStore()
    pmStore.current = [pm: "Read and change all your data,Fill passwords"]
    let manager = DefaultExtensionInstaller(id: pm, name: "Bitwarden", store: pmStore)
    var pmAsked = false
    manager.askApproval = { _ in pmAsked = true; return false }
    let state3 = await manager.install()
    XCTAssertEqual(state3, .installed)
    XCTAssertEqual(pmStore.calls, ["fetch \(pm)", "install \(pm) Read and change all your data,Fill passwords"])
    XCTAssertFalse(pmAsked)
  }

  func testAFailureIsTriedAgain() async {
    // The store unreachable: it failed, the caller tries again later (the next launch, Try again), and then it's in.
    let store = FakeStore()
    store.current = [id: expected]
    store.unreachable = true
    let installer = blocker(store)
    let state4 = await installer.install()
    XCTAssertEqual(state4, .failed("store unreachable"))
    XCTAssertEqual(store.installed, [])
    XCTAssertTrue(installer.hasFailed, "Settings: didn't install, and a retry keeps saying so")
    store.unreachable = false
    let state5 = await installer.install()
    XCTAssertEqual(state5, .installed)
    XCTAssertFalse(installer.hasFailed, "in: the row is normal again")

    // The account closing (or Dew quitting) ends it there: no store fetch.
    let closing = FakeStore()
    closing.current = [id: expected]
    closing.accountClosesAt = id
    let state6 = await blocker(closing).install()
    XCTAssertEqual(state6, .failed("account closed"))
    XCTAssertEqual(closing.calls, ["install \(id) \(expected)"])

    // Not on the store (delisted): failed, nothing asked.
    let state7 = await blocker(FakeStore()).install()
    XCTAssertEqual(state7, .failed("not on the store"))
  }
}
