import AppKit
import WebKit
import XCTest
@testable import DewCore

/// What a WebKit page leaves to the app and Dew answers as a Chromium page would: where a modifier-clicked link opens
/// (`OpenDisposition.forLinkClick`), and the editable focus its frames report (`WebKitFocusScript`, run here in a real
/// DOM, in a content world of its own as in the app; the editable frames are kept as `WebKitBrowserHandle` keeps them).
@MainActor
final class WebKitPageInputTests: XCTestCase {
  func testLinkClickDispositionsMatchChromiumsOnAMac() {
    let rows: [(String, NSEvent.ModifierFlags, Bool, OpenDisposition?)] = [
      ("plain click", [], false, nil),
      ("⌘", .command, false, .newBackgroundTab),
      ("⌘⇧", [.command, .shift], false, .newForegroundTab),
      ("middle", [], true, .newBackgroundTab),
      ("⇧-middle", .shift, true, .newForegroundTab),
      ("⌥-middle", .option, true, .newBackgroundTab),
      ("⇧", .shift, false, .newWindow),
      ("⌘⌥ (Peek)", [.command, .option], false, .newWindow),
      ("⌘⌥⇧", [.command, .option, .shift], false, .newForegroundTab),
      ("⌥ alone: Chromium's download, not a page", .option, false, nil),
      ("⌃ alone: a right-click", .control, false, nil),
      ("Caps Lock and fn change nothing", [.capsLock, .function], false, nil),
    ]
    for (name, modifiers, middle, expected) in rows {
      XCTAssertEqual(OpenDisposition.forLinkClick(modifiers: modifiers, middleButton: middle), expected, name)
    }
  }

  /// Where a page an agent drives runs: in place when it shows, else lent to a window nobody sees, leaving its picture in
  /// a window that can show again; never out of WebKit's own windows or from under its docked Web Inspector.
  func testADrivenPageThatDoesntShowIsLentUnlessSomethingHoldsIt() {
    typealias Row = (String, shows: Bool, window: Bool, inView: Bool, own: Bool, inspector: Bool, WebKitDrivePlace)
    let rows: [Row] = [
      ("in a window in front", true, true, true, false, false, .inPlace),
      ("a background tab", false, false, true, false, false, .lent(stillPicture: false)),
      ("a covered, minimized or hidden window's page", false, true, true, false, false, .lent(stillPicture: true)),
      ("full screen or Picture in Picture, hidden", false, true, false, true, false, .stays(.webKitsOwnWindow)),
      ("its Web Inspector docked", false, false, true, false, true, .stays(.inspector)),
      ("moving between panes", false, false, false, false, false, .stays(.elsewhere)),
      ("full screen on screen", true, true, false, true, false, .inPlace),
    ]
    for (name, shows, window, inView, own, inspector, expected) in rows {
      XCTAssertEqual(WebKitDrivePlace(showsInPlace: shows, inWindow: window, inItsView: inView, inWebKitsOwnWindow: own,
                                      inspectorShown: inspector), expected, name)
    }
    // Dew's windows kept on a desktop of their own (a background test run), or the screen locked or asleep: a lent page
    // wouldn't show either, and the refusal says which.
    XCTAssertEqual(WebKitDrivePlace(showsInPlace: false, inWindow: false, inItsView: true, inWebKitsOwnWindow: false,
                                    inspectorShown: false, ownDesktop: true), .stays(.ownDesktop), "kept on its own desktop")
    XCTAssertEqual(WebKitDrivePlace(showsInPlace: false, inWindow: true, inItsView: true, inWebKitsOwnWindow: false,
                                    inspectorShown: false, screenOff: true), .stays(.screenOff), "the screen locked or asleep")
    XCTAssertEqual(WebKitDrivePlace(showsInPlace: true, inWindow: true, inItsView: true, inWebKitsOwnWindow: false,
                                    inspectorShown: false, screenOff: true), .inPlace, "shown: nothing to do")
  }

  /// A drag an agent makes: WebKit moves a page's own drag only with AppKit's dragged events, never with "moved" ones.
  func testAMoveWithAButtonHeldIsThatButtonsDrag() {
    let rows: [(String, Int, NSEvent.EventType)] = [
      ("no button", 0, .mouseMoved), ("left", 1, .leftMouseDragged), ("right", 2, .rightMouseDragged),
      ("middle", 4, .otherMouseDragged), ("a side button", 8, .otherMouseDragged), ("left with others", 1 | 2 | 4, .leftMouseDragged),
      ("a bit no button has", 32, .mouseMoved),
    ]
    for (name, buttons, expected) in rows { XCTAssertEqual(WebKitPointerMove.eventType(buttons: buttons), expected, name) }
  }

  /// A mouse's side buttons: Dew moves the page only where no engine does, so a Chromium page never goes two steps
  /// (Chromium moves it on the mouse-up its page had), and the middle button keeps its own meanings.
  func testMouseSideButtonsMoveThePageOnceWhateverIsUnderThePointer() {
    XCTAssertEqual(MouseSideButton(buttonNumber: 3), .back)
    XCTAssertEqual(MouseSideButton(buttonNumber: 4), .forward)
    for other in [0, 1, 2, 5] { XCTAssertNil(MouseSideButton(buttonNumber: other), "button \(other)") }
    // WebKit's link activation: the pressed-buttons mask. A side button's link is canceled; the middle button's opens.
    XCTAssertEqual(MouseSideButton(pressedButtons: 8), .back)
    XCTAssertEqual(MouseSideButton(pressedButtons: 16), .forward)
    XCTAssertEqual(MouseSideButton(pressedButtons: 1 | 16), .forward, "held with the left button")
    for other in [0, 1, 2, 4] { XCTAssertNil(MouseSideButton(pressedButtons: other), "mask \(other)") }
    let rows: [(String, MouseSideButton.Under, Bool, Bool)] = [
      ("a Chromium page with history that way: Chromium moves it", .page(.chromium), true, false),
      ("a Chromium page without (an engine switch's page behind it): Chromium does nothing", .page(.chromium), false, true),
      ("a WebKit page: WebKit leaves it to the app", .page(.webkit), true, true),
      ("Dew's own views: no engine has the press", .dew, true, true),
    ]
    for (name, under, engineCanGo, dew) in rows {
      XCTAssertEqual(MouseSideButton.dewMovesThePage(under: under, engineCanGo: engineCanGo), dew, name)
    }
    // A navigation swipe (Logi Options+'s Back and Forward, a three-finger swipe): +1 Back, as in Chrome.
    XCTAssertEqual(MouseSideButton(swipeDeltaX: 1), .back)
    XCTAssertEqual(MouseSideButton(swipeDeltaX: -1), .forward)
    XCTAssertNil(MouseSideButton(swipeDeltaX: 0), "an up or down swipe")
  }

  // MARK: Editable focus

  final class Recorder: NSObject, WKScriptMessageHandler {
    var editable: Set<String> = []
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
      guard let body = message.body as? String, let o = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any],
            let key = o["f"] as? String, let e = o["e"] as? Bool else { return }
      if e { editable.insert(key) } else { editable.remove(key) }
    }
    var focused: Bool { !editable.isEmpty }
  }

  final class LoadWaiter: NSObject, WKNavigationDelegate {
    var done = false
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done = true }
  }

  private var webView: WKWebView!
  private var recorder: Recorder!
  private var waiter: LoadWaiter!

  private static let page = """
    <input id="text"><input id="search" type="search"><input id="password" type="password"><input id="number" type="number">
    <input id="date" type="date"><input id="checkbox" type="checkbox"><input id="range" type="range"><button id="button">B</button>
    <textarea id="area"></textarea><select id="select"><option>a</option></select>
    <div id="ce" contenteditable="true">edit</div><div id="role" role="TextBox" tabindex="0">box</div>
    <div id="plain" tabindex="0">plain</div><div id="host"></div>
    <iframe id="frame" srcdoc="<input id='inner'><button id='innerButton'>b</button>"></iframe>
    <script>
      document.getElementById('host').attachShadow({ mode: 'open' }).innerHTML = '<input id="shadowed"><button id="shadowButton">s</button>';
    </script>
    """

  private func load() async throws {
    let configuration = WKWebViewConfiguration()
    let world = WKContentWorld.world(name: "dew-test")
    recorder = Recorder()
    configuration.userContentController.add(recorder, contentWorld: world, name: "focus")
    configuration.userContentController.addUserScript(WKUserScript(source: WebKitFocusScript.source(handler: "focus"),
                                                                   injectionTime: .atDocumentStart, forMainFrameOnly: false, in: world))
    webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
    waiter = LoadWaiter()
    webView.navigationDelegate = waiter
    webView.loadHTMLString("<!doctype html><html><body>\(Self.page)</body></html>", baseURL: URL(string: "https://fields.example.com/")!)
    try await until("loaded") { self.waiter.done }
    try await js("document.getElementById('frame').contentDocument.readyState === 'complete'", until: true)
  }

  private func until(_ what: String, timeout: TimeInterval = 5, _ condition: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
      guard Date() < deadline else { return XCTFail("timed out: \(what)") }
      try await Task.sleep(for: .milliseconds(20))
    }
  }

  @discardableResult
  private func js(_ script: String, until value: Bool? = nil) async throws -> Any? {
    guard let value else { return try await webView.evaluateJavaScript(script) }
    let deadline = Date().addingTimeInterval(5)
    while Date() < deadline {
      if (try await webView.evaluateJavaScript(script) as? Bool) == value { return value }
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTFail("timed out: \(script)")
    return nil
  }

  /// Focuses `selector` (`in`: a document other than the page's, as a script expression), checks it has the focus, and
  /// waits for the report; a state that doesn't change posts nothing, so then it's checked once the focus settled.
  private func focus(_ selector: String, in document: String = "document", expect editable: Bool, _ name: String) async throws {
    let focused = try await js("(() => { const d = \(document), el = d.querySelector('\(selector)'); el.focus(); " +
                               "let a = d.activeElement; while (a && a.shadowRoot && a.shadowRoot.activeElement) a = a.shadowRoot.activeElement; " +
                               "return a === el })()") as? Bool
    XCTAssertEqual(focused, true, "\(name): has the focus")
    if recorder.focused != editable { try await until(name) { self.recorder.focused == editable } }
    try await Task.sleep(for: .milliseconds(60))
    XCTAssertEqual(recorder.focused, editable, name)
  }

  func testFieldsThatTakeTextReportEditableFocusAndOthersDont() async throws {
    try await load()
    XCTAssertFalse(recorder.focused, "nothing is focused at load")
    let rows: [(String, Bool)] = [
      ("#text", true), ("#button", false), ("#search", true), ("#checkbox", false), ("#password", true), ("#plain", false),
      ("#number", true), ("#range", false), ("#area", true), ("#date", false), ("#select", true),
      ("#ce", true), ("#plain", false), ("#role", true),
    ]
    for (selector, editable) in rows { try await focus(selector, expect: editable, selector) }
  }

  func testShadowRootsAndFramesReportTheirOwnFields() async throws {
    try await load()
    let shadow = "document.getElementById('host').shadowRoot"
    try await focus("#shadowed", in: shadow, expect: true, "an open shadow root's input")
    try await focus("#shadowButton", in: shadow, expect: false, "its button")
    let frame = "document.getElementById('frame').contentDocument"
    try await focus("#text", expect: true, "the main frame's field")
    // Into the frame: the main frame's focus is the frame element (not editable), the frame's own field is.
    try await focus("#inner", in: frame, expect: true, "the frame's field")
    XCTAssertEqual(recorder.editable.count, 1, "only the frame has a field focused")
    try await focus("#innerButton", in: frame, expect: false, "the frame's button")
    try await focus("#inner", in: frame, expect: true, "the frame's field again")
    try await focus("#button", expect: false, "back in the main frame, on a button: the frame let its field go")
  }

  func testAFieldThatLosesTheFocusOrLeavesTheDocumentIsntEditableFocusAnyMore() async throws {
    try await load()
    try await focus("#text", expect: true, "the field")
    try await js("document.activeElement.blur(); 0")
    try await until("blurred") { !self.recorder.focused }
    try await focus("#area", expect: true, "the textarea")
    // Taken out of the document while focused: no focus event; the next key says so.
    try await js("document.getElementById('area').remove(); 0")
    try await js("document.dispatchEvent(new KeyboardEvent('keyup', { key: 'a' })); 0")
    try await until("the removed field isn't focus any more") { !self.recorder.focused }
  }

  func testAFrameWithAFocusedFieldThatGoesAwaySaysItHasNone() async throws {
    try await load()
    try await focus("#inner", in: "document.getElementById('frame').contentDocument", expect: true, "the frame's field")
    try await js("document.getElementById('frame').remove(); 0")
    try await until("the frame's document went (pagehide)") { !self.recorder.focused }
  }
  /// WebKit's "Search With Google" on a selection: Dew's item in its place once the selection reads; gone when Dew offers
  /// none (an address that isn't a web page's, as in Chromium), not left to search in another browser; kept only when
  /// the selection can't be read. The selection is read only when WebKit's item is there.
  func testWebKitsSearchWithIsDewsItemOrNoneOnceTheSelectionReads() {
    func menu() -> NSMenu {
      let menu = NSMenu()
      for (id, title) in [("LookUp", "Look Up"), ("SearchWeb", "Search with Google"), ("Copy", "Copy")] {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.identifier = NSUserInterfaceItemIdentifier("WKMenuItemIdentifier" + id)
        menu.addItem(item)
      }
      return menu
    }
    func items(_ selection: String) -> [ContextMenuAction] {
      TabRuntime.selectionItem(ContextMenuContext(selectionText: selection), engine: .duckDuckGo).map { [$0.action] } ?? []
    }
    let rows: [(selection: String?, titles: [String])] = [
      ("red flowers", ["Look Up", "Search DuckDuckGo for “red flowers”", "Copy"]),
      ("example.com", ["Look Up", "Go to example.com", "Copy"]),
      ("mailto:a@example.com", ["Look Up", "Copy"]),
      (nil, ["Look Up", "Search with Google", "Copy"]),
      ("", ["Look Up", "Search with Google", "Copy"]),
    ]
    for row in rows {
      let m = menu()
      WebKitSearchWebItem.replace(in: m, selection: { row.selection }, items: items,
                                  make: { action, _ in NSMenuItem(title: action.title, action: nil, keyEquivalent: "") })
      XCTAssertEqual(m.items.map(\.title), row.titles, row.selection ?? "not read")
    }
    // Gone from between two lines: one line left.
    let lined = menu()
    lined.insertItem(.separator(), at: 1)
    lined.insertItem(.separator(), at: 3)
    WebKitSearchWebItem.replace(in: lined, selection: { "mailto:a@example.com" }, items: items,
                                make: { action, _ in NSMenuItem(title: action.title, action: nil, keyEquivalent: "") })
    XCTAssertEqual(lined.items.map { $0.isSeparatorItem ? "-" : $0.title }, ["Look Up", "-", "Copy"])
    let withoutIt = NSMenu()
    withoutIt.addItem(NSMenuItem(title: "Copy", action: nil, keyEquivalent: ""))
    var read = false
    XCTAssertFalse(WebKitSearchWebItem.replace(in: withoutIt, selection: { read = true; return "x" }, items: items,
                                               make: { action, _ in NSMenuItem(title: action.title, action: nil, keyEquivalent: "") }))
    XCTAssertFalse(read, "no selection read without WebKit's item")
  }
}

