import XCTest
@testable import DewCore

/// What `dew snapshot` takes from Chromium's Annotated Page Content: the proto read by hand (`AnnotatedPage`), the
/// frames the page script stops at walked into the script's items (`DewSnapshot.engineFrames`), and those put in
/// place (`filling`). The engine side is covered end to end in `ui/dew cli*`.
final class DewSnapshotPageContentTests: XCTestCase {
  /// A protobuf message written by hand, as Chromium writes one.
  struct Proto {
    var bytes: [UInt8] = []

    mutating func varint(_ value: UInt64) {
      var v = value
      while v >= 0x80 { bytes.append(UInt8(v & 0x7f) | 0x80); v >>= 7 }
      bytes.append(UInt8(v))
    }
    func with(_ body: (inout Proto) -> Void) -> Proto { var p = self; body(&p); return p }
    mutating func int(_ field: Int, _ value: Int) { varint(UInt64(field << 3)); varint(UInt64(bitPattern: Int64(value))) }
    mutating func bool(_ field: Int, _ value: Bool) { int(field, value ? 1 : 0) }
    mutating func bytes(_ field: Int, _ data: [UInt8]) { varint(UInt64(field << 3 | 2)); varint(UInt64(data.count)); bytes += data }
    mutating func string(_ field: Int, _ text: String) { bytes(field, Array(text.utf8)) }
    mutating func message(_ field: Int, _ inner: Proto) { bytes(field, inner.bytes) }
    mutating func packed(_ field: Int, _ values: [Int]) {
      var inner = Proto()
      values.forEach { inner.varint(UInt64($0)) }
      bytes(field, inner.bytes)
    }
  }

  static func rect(_ x: Int, _ y: Int, _ w: Int, _ h: Int) -> Proto {
    Proto().with { $0.int(1, x); $0.int(2, y); $0.int(3, w); $0.int(4, h) }
  }

  /// A ContentNode: attributes from `body`, then children.
  static func node(_ kind: AnnotatedPage.Kind, id: Int? = nil, box: Proto? = rect(0, 0, 100, 20), visible: Bool = true,
                   _ body: (inout Proto) -> Void = { _ in }, children: [Proto] = []) -> Proto {
    var attributes = Proto()
    if let id { attributes.int(2, id) }
    attributes.int(3, kind.rawValue)
    if let box {
      attributes.message(4, Proto().with { g in
        g.message(1, box)
        if visible { g.message(2, box) }
      })
    }
    body(&attributes)
    var node = Proto()
    children.forEach { node.message(1, $0) }
    node.message(2, attributes)
    return node
  }

  static func text(_ words: String, box: Proto? = rect(0, 0, 100, 20), visible: Bool = true) -> Proto {
    node(.text, box: box, visible: visible, { $0.message(10, Proto().with { $0.string(1, words) }) })
  }

  static func frame(origin: String, url: String, document: String, focused: Int? = nil) -> Proto {
    Proto().with { f in
      f.message(1, Proto().with { $0.string(2, origin) })
      if let focused { f.message(2, Proto().with { $0.int(2, focused) }) }
      f.message(3, Proto().with { $0.string(1, document) })
      f.string(4, url)
      f.string(5, "Title")
    }
  }

  static func page(_ children: [Proto], focused: Int? = nil) -> Data {
    let p = Proto().with { p in
      p.int(1, 1)
      p.message(2, node(.root, id: 1, children: children))
      p.message(3, frame(origin: "https://a.test", url: "https://a.test/page", document: "D1", focused: focused))
      p.message(5, rect(0, 0, 800, 600))
      p.int(6, 1)
    }
    return Data(p.bytes)
  }

  static func control(_ type: Int, id: Int, name: String = "", value: String? = nil, checked: Bool = false, required: Bool = false,
                      placeholder: String = "", options: [(String, Bool)] = []) -> (inout Proto) -> Void {
    { a in
      a.message(20, Proto().with { c in
        c.string(1, name)
        if let value { c.string(2, value) }
        c.int(3, type)
        for (text, selected) in options { c.message(4, Proto().with { $0.string(2, text); if selected { $0.bool(3, true) } }) }
        if !placeholder.isEmpty { c.string(5, placeholder) }
        if checked { c.bool(6, true) }
        if required { c.bool(7, true) }
      })
      a.message(21, Proto().with { $0.bool(7, true); $0.packed(15, [0]) })
    }
  }

  func testReadsTheProto() throws {
    let page = try AnnotatedPage(proto: Self.page([Self.text("Hello")], focused: 7))
    XCTAssertEqual(page.mainFrame.origin, "https://a.test")
    XCTAssertEqual(page.mainFrame.url, "https://a.test/page")
    XCTAssertEqual(page.mainFrame.focusedNode, 7)
    XCTAssertEqual(page.root?.kind, .root)
    XCTAssertEqual(page.root?.children.first?.text, "Hello")
  }

  func testSkipsFieldsItDoesntKnowAndRefusesBrokenOnes() throws {
    var extra = Proto()
    extra.int(99, 5)                                     // a varint field from a newer engine
    extra.bytes(98, [1, 2, 3])                           // a message field from a newer engine
    extra.varint(UInt64(97 << 3 | 5)); extra.bytes += [0, 0, 0, 0]  // fixed32
    let data = Data(extra.bytes) + Self.page([Self.text("Still read")])
    XCTAssertEqual(try AnnotatedPage(proto: data).root?.children.first?.text, "Still read")
    XCTAssertThrowsError(try AnnotatedPage(proto: Data([0x12, 0x40, 0x01])), "a length past the end")
    // Negative int32s are ten bytes.
    let negative = Proto().with { $0.message(2, Self.node(.root, box: Self.rect(-20, -9999, 5, 5))) }
    XCTAssertEqual(try AnnotatedPage(proto: Data(negative.bytes)).root?.outerBox?.y, -9999)
    // Deeper than any page: refused, not a crash.
    var deep = Self.text("Bottom")
    for _ in 0...AnnotatedPage.maxDepth { deep = Self.node(.container, children: [deep]) }
    XCTAssertThrowsError(try AnnotatedPage(proto: Data(Proto().with { $0.message(2, deep) }.bytes)))
  }

  /// The page's main document holding a cross-origin frame with `children` in it.
  static func crossFrame(origin: String = "https://b.test", box: Proto? = rect(10, 300, 400, 100), visible: Bool = true,
                         _ children: [Proto]) -> Proto {
    node(.iframe, box: box, visible: visible, { $0.message(9, Proto().with { $0.message(3, frame(origin: origin, url: origin + "/f", document: "D2")) }) },
         children: [node(.root, children: children)])
  }

  func frames(_ children: [Proto], all: Bool = false, focused: Int? = nil, view: DewSnapshot.EngineView = .init()) throws -> [DewSnapshot.EngineFrame] {
    DewSnapshot.engineFrames(try AnnotatedPage(proto: Self.page(children, focused: focused)), all: all, view: view)
  }

  func lines(_ items: [DewSnapshot.Item]) -> [String] { items.map { String(repeating: "  ", count: $0.depth) + DewSnapshot.line($0) } }

  /// A frame's words are as long as the page's own: to their end, or marked where they're cut, and `full` has them all.
  func testAFramesLongWordsAreWholeOrSaidToBeCut() throws {
    func words(_ count: Int, _ end: String) -> String { String(repeating: "Dry and clean. ", count: count / 15) + end }
    let paragraph = words(900, "Except on Friday."), long = words(5_000, "The end.")
    let inside = [Self.text(paragraph), Self.node(.container, children: [Self.text(long)])]
    let page = try AnnotatedPage(proto: Self.page([Self.crossFrame(inside)]))
    let said = try XCTUnwrap(DewSnapshot.engineFrames(page, all: true).first).items.filter { $0.kind == .text }
    XCTAssertEqual(said.map(\.clipped), [0, long.count - DewSnapshot.wordsMost + 1])
    XCTAssertEqual(said.first?.name, paragraph)
    XCTAssertTrue(DewSnapshot.line(said[1]).hasSuffix("…\" (+\(said[1].clipped) characters: --full)"))
    let full = try XCTUnwrap(DewSnapshot.engineFrames(page, all: true, full: true).first).items.filter { $0.kind == .text }
    XCTAssertEqual(full.map(\.name), [paragraph, long])
  }

  func testOnlyCrossOriginFramesAndInOrder() throws {
    let found = try frames([
      Self.text("Main text"),
      Self.node(.formControl, id: 2, Self.control(17, id: 2, name: "Main button")),
      // A same-origin frame: the script walks it, but a cross-origin frame inside it is the script's to stop at too.
      Self.node(.iframe, { $0.message(9, Proto().with { $0.message(3, Self.frame(origin: "https://a.test", url: "https://a.test/s", document: "D3")) }) },
                children: [Self.node(.root, children: [Self.crossFrame(origin: "https://c.test", [Self.text("In c")])])]),
      Self.crossFrame([Self.text("In b")]),
    ])
    XCTAssertEqual(found.map(\.origin), ["https://c.test", "https://b.test"])
    XCTAssertEqual(found.map { lines($0.items) }, [["\"In c\""], ["\"In b\""]], "nothing from the main document")
  }

  func testControlsTextAndHeadingsInAFrame() throws {
    let found = try frames([Self.crossFrame([
      Self.node(.heading, id: 2, { $0.message(10, Proto().with { $0.message(3, Proto().with { $0.int(1, 4) }) }) }, children: [Self.text("Pay")]),
      Self.node(.paragraph, children: [Self.text("Hello"), Self.text("there")]),
      Self.node(.formControl, id: 3, box: Self.rect(20, 320, 100, 20), Self.control(10, id: 3, name: "card", value: "4111", required: true)),
      Self.node(.formControl, id: 4, box: Self.rect(20, 350, 20, 20), Self.control(2, id: 4, checked: true)),
      Self.node(.anchor, id: 5, box: Self.rect(20, 380, 50, 10), { $0.message(14, Proto().with { $0.string(1, "https://b.test/help/") }) }, children: [Self.text("Help")]),
    ])], focused: nil)
    XCTAssertEqual(lines(found.first?.items ?? []), [
      "h1 \"Pay\"", "\"Hello there\"", "textbox = \"••••\" (required) at 70,330", "checkbox (checked) at 30,360", "link \"Help\" → /help/ at 45,385",
    ])
    XCTAssertTrue(found.first?.items.allSatisfy { $0.ref == nil } == true, "no refs in another site's frame")
  }

  /// A drop-down list in another site's frame says its options, as the page script's do: what's picked, and what can be.
  func testADropDownInAFrameSaysItsOptions() throws {
    let found = try frames([Self.crossFrame([
      Self.node(.formControl, id: 3, box: Self.rect(20, 320, 100, 20),
                Self.control(12, id: 3, name: "service", options: [("Choose…", true), ("Window cleaning", false), ("Gutters", false)])),
    ])], focused: nil)
    XCTAssertEqual(lines(found.first?.items ?? []), [
      #"combobox = "Choose…" at 70,330 options: "Choose…" | "Window cleaning" | "Gutters""#,
    ])
  }

  func testLabelsNameTheirFieldsAndSecretsStayOut() throws {
    let found = try frames([Self.crossFrame([
      Self.node(.container, { $0.int(25, 3) }, children: [Self.text("Username"), Self.node(.formControl, id: 9, Self.control(10, id: 9, value: "inner"))]),
      Self.node(.formControl, id: 3, Self.control(10, id: 3, value: "ada")),
      Self.node(.formControl, id: 4, { a in
        Self.control(6, id: 4)(&a)
        a.int(29, 2)  // REDACTION_DECISION_REDACTED_HAS_BEEN_PASSWORD
      }),
      Self.node(.formControl, id: 5, { a in
        Self.control(10, id: 5)(&a)
        a.int(29, 6)  // REDACTION_DECISION_REDACTED_CUSTOM_PASSWORD_CSS
      }),
      Self.node(.formControl, id: 6, Self.control(6, id: 6, value: "")),
    ])])
    let controls = (found.first?.items ?? []).filter { $0.kind == .control }
    XCTAssertEqual(controls.map(\.name), ["", "Username", "", "", ""], "a label names its field, without another field's value")
    XCTAssertEqual(controls.map(\.value), ["••••", "••••", "••••", "••••", ""],
                   "what's typed in another site's frame shows as set or empty, Chromium's redactions too")
  }

  func testNoClickableNoise() throws {
    // A wrapper that delegates its children's clicks, and a field's inner editor: neither is a control of its own.
    let found = try frames([Self.crossFrame([
      Self.node(.container, { $0.message(21, Proto().with { $0.packed(15, [1]) }) }, children: [
        Self.node(.formControl, id: 3, Self.control(17, id: 3, name: "Go"), children: [
          Self.node(.container, { $0.message(21, Proto().with { $0.packed(15, [4]) }) }, children: [Self.text("Go")]),
        ]),
      ]),
      Self.node(.container, { $0.message(21, Proto().with { $0.packed(15, [5]) }) }, children: [Self.text("Pointer only")]),
      Self.node(.container, { $0.message(21, Proto().with { $0.packed(15, [1]) }) }, children: [Self.text("Card")]),
    ])])
    XCTAssertEqual(lines(found.first?.items ?? []).map { $0.components(separatedBy: " at ").first! },
                   ["button \"Go\"", "\"Pointer only\"", "clickable \"Card\""])
  }

  func testViewportAllAndHidden() throws {
    let children = [
      Self.text("On screen"),
      Self.node(.container, box: Self.rect(0, 2000, 100, 20), visible: false, children: [
        Self.text("Below", box: Self.rect(0, 2000, 100, 20), visible: false),
      ]),
      Self.text("Off the page", box: Self.rect(-9999, 0, 100, 20), visible: false),
      Self.node(.container, { $0.packed(15, [13]) }, children: [Self.text("Hidden until found")]),
      Self.node(.container, box: Self.rect(0, 2000, 100, 20), visible: false, { $0.message(4, Proto().with { $0.int(8, 3) }) },
                children: [Self.text("Fixed")]),
    ]
    XCTAssertEqual(try frames([Self.crossFrame(children)]).first?.items.map(\.name), ["On screen", "Fixed"])
    XCTAssertEqual(try frames([Self.crossFrame(children)], all: true).first?.items.map(\.name), ["On screen", "Below", "Fixed"])
    // Scrolled down 3000px: what's above the viewport is still on the page (off screen, with --all), not placed off it.
    let above = [Self.text("Above", box: Self.rect(0, -2500, 100, 20), visible: false), Self.text("Off the page", box: Self.rect(-9999, 0, 100, 20), visible: false)]
    XCTAssertEqual(try frames([Self.crossFrame(above)], all: true, view: .init(scrollY: 3000)).first?.items.map(\.name), ["Above"])
  }

  func testTheEnginesDevicePixelsBecomeThePagesCSSPixels() throws {
    // At 2x (a Retina screen, or 200% zoom): the engine's 200,600 is the page's 100,300.
    let found = try frames([Self.crossFrame(box: Self.rect(20, 500, 800, 200), [
      Self.node(.formControl, id: 3, box: Self.rect(180, 580, 40, 40), Self.control(17, id: 3, name: "Pay")),
    ])], view: .init(devicePixelRatio: 2))
    XCTAssertEqual(found.first?.items.first?.point, [100, 300])
    XCTAssertEqual(found.first?.box, [10, 250, 400, 100])
  }

  /// A frame the page script stopped at, where it found it.
  func scriptFrame(_ origin: String, depth: Int = 0, box: [Int]?, onScreen: Bool = true) -> DewSnapshot.Item {
    var item = DewSnapshot.Item(kind: .frame, depth: depth, url: origin, seenInto: false, reason: "cross-origin", onScreen: onScreen)
    item.box = box
    return item
  }

  func testFillsTheFramesTheScriptStoppedAt() {
    // As the script gives them: b.test in the page, c.test inside a same-origin frame it walked, d.test that the engine
    // doesn't have.
    let script = DewSnapshot(document: "d", items: [
      DewSnapshot.Item(kind: .control, ref: 3, role: "button", name: "Main"),
      scriptFrame("https://b.test", box: [10, 300, 400, 100]),
      DewSnapshot.Item(kind: .frame, url: "/same", seenInto: true),
      scriptFrame("https://c.test", depth: 1, box: [20, 900, 300, 80], onScreen: false),
      scriptFrame("https://d.test", box: [10, 450, 400, 100]),
    ])
    var pay = DewSnapshot.Item(kind: .control, role: "button", name: "Pay")
    pay.point = [40, 300]
    let filled = script.filling([
      DewSnapshot.EngineFrame(origin: "https://b.test", items: [pay], onScreen: true, box: [10, 300, 400, 100]),
      DewSnapshot.EngineFrame(origin: "https://c.test", items: [DewSnapshot.Item(kind: .text, name: "In c")], onScreen: false, box: [21, 901, 300, 80]),
    ])
    XCTAssertEqual(lines(filled.items), [
      "@3 button \"Main\"",
      "frame \"https://b.test\" (\(DewSnapshot.engineFrameReason))", "  button \"Pay\" at 40,300",
      "frame \"/same\"",
      "  frame \"https://c.test\" (\(DewSnapshot.engineFrameReason))", "    \"In c\"",
      "frame \"https://d.test\", not seen into: cross-origin",
    ])
    XCTAssertEqual(filled.items[5].onScreen, false, "what's in an off-screen frame is off screen")
    let header = filled.header(shown: filled.items, cut: false)
    XCTAssertTrue(header.contains("2 of them another site's, read by the engine"), header)
  }

  func testAHiddenFrameOfTheSameSiteDoesntTakeAnothersPlace() {
    // The engine lists a transparent and a zero-size frame of b.test before the one the script found (and lists).
    let script = DewSnapshot(document: "d", items: [scriptFrame("https://b.test", box: [10, 300, 420, 220])])
    let decoy = DewSnapshot.Item(kind: .text, name: "Decoy")
    let filled = script.filling([
      DewSnapshot.EngineFrame(origin: "https://b.test", items: [decoy], onScreen: true, box: [10, 76, 420, 220]),
      DewSnapshot.EngineFrame(origin: "https://b.test", items: [decoy], onScreen: false, box: [10, 300, 0, 0]),
      DewSnapshot.EngineFrame(origin: "https://b.test", items: [DewSnapshot.Item(kind: .text, name: "Real")], onScreen: true, box: [10, 301, 420, 219]),
    ])
    XCTAssertEqual(filled.items.map(\.name), ["", "Real"])
    // Nothing where the script found it: left as the script had it, not filled with another frame's content.
    let nowhere = DewSnapshot(document: "d", items: [scriptFrame("https://b.test", box: [10, 900, 420, 220])]).filling([
      DewSnapshot.EngineFrame(origin: "https://b.test", items: [decoy], onScreen: true, box: [10, 76, 420, 220]),
    ])
    XCTAssertEqual(nowhere.items.map(\.seenInto), [false])
    // Two that fit (a transparent frame stacked on the shown one): neither is taken.
    let stacked = DewSnapshot(document: "d", items: [scriptFrame("https://b.test", box: [10, 300, 420, 220])]).filling([
      DewSnapshot.EngineFrame(origin: "https://b.test", items: [decoy], onScreen: true, box: [10, 300, 420, 220]),
      DewSnapshot.EngineFrame(origin: "https://b.test", items: [DewSnapshot.Item(kind: .text, name: "Real")], onScreen: true, box: [10, 300, 420, 220]),
    ])
    XCTAssertEqual(stacked.items.map(\.seenInto), [false])
  }

  func testAFrameTheEngineDidntAnswerForSaysSo() {
    let said = DewSnapshot(document: "d", items: [scriptFrame("https://b.test", box: nil)]).sayingEngineDidntAnswer()
    XCTAssertEqual(DewSnapshot.line(said.items[0]), "frame \"https://b.test\", not seen into: \(DewSnapshot.engineDidntAnswer)")
  }

  func testDiffComparesRefLessControlsByWhatTheySay() {
    var pay = DewSnapshot.Item(kind: .control, role: "button", name: "Pay")
    pay.point = [40, 300]
    var moved = pay
    moved.point = [40, 100]
    let before = DewSnapshot(document: "d", items: [pay, DewSnapshot.Item(kind: .control, role: "button", name: "Old")])
    let after = DewSnapshot(document: "d", items: [moved, DewSnapshot.Item(kind: .control, role: "button", name: "New")])
    let diff = DewSnapshot.diff(from: before, to: after)
    XCTAssertEqual(DewSnapshot.render(diff), ["+ button \"New\"", "- button \"Old\""], "a move isn't a change")
  }

  func testRedactedWordsInATextFieldNeverReachTheSnapshot() throws {
    // Chromium leaves the value out; whatever else it says about the field, its name and placeholder are all there is.
    let found = try frames([Self.crossFrame([Self.node(.formControl, id: 3, { a in
      Self.control(10, id: 3, placeholder: "Code")(&a)
      a.int(29, 8)  // one-time code
    })])])
    XCTAssertEqual(found.first?.items.first?.value, "••••")
    XCTAssertEqual(found.first?.items.first?.name, "Code")
  }
}
