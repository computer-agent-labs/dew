import AppKit
import XCTest
@testable import DewCore

/// Which Dew panels take the Mac's keyboard as they show (`PanelKeyboard`), and offers held while Dew is behind
/// (`PendingOffer`).
@MainActor
final class PanelKeyboardTests: XCTestCase {
  func testTheRule() {
    typealias I = PanelKeyboard.Inputs
    let rows: [(String, I, PanelKeyboard.Decision)] = [
      ("Dew in front", I(dewInFront: true), .take),
      ("Dew in front, an agent's input", I(dewInFront: true, agentInput: true), .take),
      ("behind, from a window that has the keyboard (a popover from Quick Search)", I(dewInFront: false, openerHasKeyboard: true), .take),
      ("behind, the person asked over another app (⌥⌘N, the menu-bar icon)", I(dewInFront: false, personAsked: true), .take),
      ("behind, the person's own click in Dew, before macOS says Dew is in front", I(dewInFront: false, personInput: true), .take),
      ("behind, an agent's input: refused", I(dewInFront: false, agentInput: true), .refuse),
      ("behind, an agent's input while the last event was the person's", I(dewInFront: false, personInput: true, agentInput: true), .refuse),
      ("behind, an agent's input from a window with the keyboard", I(dewInFront: false, openerHasKeyboard: true, agentInput: true), .take),
      ("behind, nobody asked (a popover whose anchor came back)", I(dewInFront: false), .showWithout),
    ]
    for (name, inputs, expected) in rows {
      XCTAssertEqual(PanelKeyboard.decide(inputs), expected, name)
    }
  }

  func testThePersonsInputIsTheirOwnClickOrKeyInDewJustNow() {
    let rows: [(String, NSEvent.EventType, Bool, TimeInterval, Bool, Bool)] = [
      ("a click in a Dew window", .leftMouseUp, true, 0.05, false, true),
      ("a key in a Dew window", .keyDown, true, 0.05, false, true),
      ("an agent's click", .leftMouseUp, true, 0.05, true, false),
      ("a click two seconds ago", .leftMouseUp, true, 2, false, false),
      ("not in a window (an app-wide event)", .leftMouseUp, false, 0.05, false, false),
      ("the pointer moving", .mouseMoved, true, 0.05, false, false),
    ]
    for (name, type, inWindow, age, byAgent, expected) in rows {
      XCTAssertEqual(PanelKeyboard.isPersonInput(type: type, inWindow: inWindow, age: age, byAgent: byAgent), expected, name)
    }
  }

  func testAnOfferHeldWhileBehindIsMadeWhenDewComesForwardOnlyForTheSamePage() {
    struct Page: Equatable { var tab: Int; var url: String }
    var offer = PendingOffer<Page>()
    offer.hold(Page(tab: 1, url: "https://example.jp/"))
    XCTAssertEqual(offer.take(showing: Page(tab: 1, url: "https://example.jp/")), Page(tab: 1, url: "https://example.jp/"),
                   "the same page showing: made")
    XCTAssertNil(offer.take(showing: Page(tab: 1, url: "https://example.jp/")), "made once")

    offer.hold(Page(tab: 1, url: "https://example.jp/"))
    XCTAssertNil(offer.take(showing: Page(tab: 2, url: "https://example.jp/")), "another page showing: dropped")
    XCTAssertNil(offer.take(showing: Page(tab: 1, url: "https://example.jp/")), "and not made later")

    offer.hold(Page(tab: 1, url: "https://example.jp/"))
    XCTAssertNil(offer.take(showing: Page(tab: 1, url: "https://example.jp/other")), "the page went elsewhere: dropped")

    offer.hold(Page(tab: 1, url: "https://example.jp/"))
    offer.hold(Page(tab: 3, url: "https://example.de/"))
    XCTAssertNil(offer.take(showing: Page(tab: 1, url: "https://example.jp/")), "a later offer replaces it")

    offer.hold(Page(tab: 1, url: "https://example.jp/"))
    XCTAssertNil(offer.take(showing: nil), "no page showing: dropped")
  }

  /// Two commands at once (Dew Agent beside an outside agent): a refusal is the command's whose code asked; one from work
  /// that follows input (an update after a click) is the latest delivering command's, not an older one's.
  func testARefusalIsItsOwnCommandsNotAnotherRunningAtTheSameTime() async {
    final class Gate: @unchecked Sendable { var open: CheckedContinuation<Void, Never>? }
    let gate = Gate()
    let older = Task { @MainActor in
      await AgentInput.during { () -> String? in
        await withCheckedContinuation { gate.open = $0 }
        return AgentInput.command?.refusedKeyboard
      }
    }
    while gate.open == nil { await Task.yield() }
    let newer = await AgentInput.during { () -> String? in
      PanelKeyboard.refuse("Quick Search")
      return AgentInput.command?.refusedKeyboard
    }
    XCTAssertEqual(newer, PanelKeyboard.refusal("Quick Search"), "the command that asked hears it")
    // From outside any command's code (as an update after a click; detached, so no command's task-local): the latest
    // running command's, this one, not the older one still running.
    let latest = await AgentInput.during { () -> String? in
      await Task.detached { await MainActor.run { PanelKeyboard.refuse("a popover") } }.value
      return AgentInput.command?.refusedKeyboard
    }
    XCTAssertEqual(latest, PanelKeyboard.refusal("a popover"), "work after its input: the latest delivering command's")
    gate.open?.resume()
    let olderHeard = await older.value
    XCTAssertNil(olderHeard, "the command running beside them hears neither")
  }

  func testDewComingForwardIsHeardOnceEachTime() {
    PanelKeyboard.frontOverride = false
    defer { PanelKeyboard.frontOverride = nil }
    final class Count: @unchecked Sendable { var value = 0 }
    let heard = Count()
    let observer = NotificationCenter.default.addObserver(forName: PanelKeyboard.cameForward, object: nil, queue: nil) { _ in heard.value += 1 }
    defer { NotificationCenter.default.removeObserver(observer) }
    XCTAssertFalse(PanelKeyboard.FrontApp.shared.isFront)
    PanelKeyboard.frontOverride = true
    XCTAssertTrue(PanelKeyboard.FrontApp.shared.isFront)
    PanelKeyboard.FrontApp.shared.refresh()
    XCTAssertEqual(heard.value, 1, "coming forward, not staying there")
    PanelKeyboard.frontOverride = false
    XCTAssertFalse(PanelKeyboard.FrontApp.shared.isFront)
    XCTAssertEqual(heard.value, 1, "going behind isn't coming forward")
  }

  /// A panel a window opens (the list under a corner card's ⌄, a popover over it) holds that window's keyboard: the
  /// window stays the one in use while the panel is key, and only its own panels count.
  func testAPanelThatTakesTheKeyboardHoldsItForItsWindow() {
    _ = NSApplication.shared
    func window() -> NSWindow {
      let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: true)
      w.isReleasedWhenClosed = false
      return w
    }
    func panel() -> NSPanel {
      let p = NSPanel(contentRect: NSRect(x: 20, y: 20, width: 120, height: 40), styleMask: [.borderless, .nonactivatingPanel],
                      backing: .buffered, defer: true)
      p.isReleasedWhenClosed = false
      return p
    }
    let mini = window(), main = window(), list = panel(), tip = panel()
    mini.addChildWindow(list, ordered: .above)
    // A panel over the list (its row's tooltip): still the mini-window's.
    list.addChildWindow(tip, ordered: .above)
    defer {
      list.removeChildWindow(tip)
      mini.removeChildWindow(list)
    }
    let rows: [(String, key: NSWindow, holder: NSWindow, Bool)] = [
      ("the window itself key", mini, mini, true),
      ("its list key", list, mini, true),
      ("a panel over its list key: the top of its parents", tip, mini, true),
      ("its list key: not another window's", list, main, false),
      ("another window key", main, mini, false),
      ("a window with none is its own", main, main, true),
    ]
    for (name, key, holder, expected) in rows {
      XCTAssertEqual(KeyboardOwner.owner(of: key) === holder, expected, name)
    }
  }

  /// What shows only while Dew is active (a page's hover card, tooltips) reads macOS's answer outside tests, and the test
  /// runner's in-front switch while one sets it (a background run counts as Dew in front).
  func testAppIsActiveIsMacOSsAnswerUnlessATestSaysOtherwise() {
    _ = NSApplication.shared  // it reads NSApp.isActive; the test bundle has no host app
    defer { PanelKeyboard.frontOverride = nil }
    PanelKeyboard.frontOverride = nil
    XCTAssertEqual(PanelKeyboard.appIsActive, NSApp.isActive, "no switch: macOS's answer")
    PanelKeyboard.frontOverride = true
    XCTAssertTrue(PanelKeyboard.appIsActive, "a run that counts as Dew in front")
    PanelKeyboard.frontOverride = false
    XCTAssertFalse(PanelKeyboard.appIsActive, "a test that puts Dew behind")
  }
}
