import GRDB
import XCTest
@testable import DewCore

/// Drawn symbols: the SVG subset's checks, the outline at each weight, the
/// catalog, storage and sync.
@MainActor
final class DrawnSymbolTests: XCTestCase {
  private let ring = #"<svg viewBox="0 0 120 120"><circle cx="60" cy="60" r="40" fill="none" stroke="black"/></svg>"#

  override func tearDown() {
    DrawnSymbolCatalog.reset()
    super.tearDown()
  }

  /// The main queue's next turn, once: the catalog's coalesced notices have gone out.
  private func drainMain() async {
    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in DispatchQueue.main.async { done.resume() } }
  }

  // MARK: The subset's checks

  /// Model-written, so untrusted: each refusal says what to change.
  func testWhatTheSubsetRefuses() {
    let svg = { (body: String) in #"<svg viewBox="0 0 120 120">"# + body + "</svg>" }
    let cases: [(String, String, String)] = [
      ("doctype", #"<!DOCTYPE svg [<!ENTITY x "y">]>"# + svg("<circle cx=\"60\" cy=\"60\" r=\"9\"/>"), "doctype"),
      ("entity", svg(#"<path d="M0 0 L&x; 9"/>"#), "entity"),
      ("comment", svg("<!-- hi --><circle cx=\"60\" cy=\"60\" r=\"9\"/>"), "doctype, comment"),
      ("script", svg("<script>alert(1)</script>"), "<script"),
      ("link", svg(#"<path d="M0 0L9 9" href="https://example.com"/>"#), "href"),
      ("image", svg(#"<image width="9" height="9"/>"#), "<image"),
      ("style attribute", svg(#"<circle cx="60" cy="60" r="9" style="fill:red"/>"#), "style, which isn't taken"),
      ("unknown element", svg(#"<polygonx points="0 0 9 9"/>"#), "isn't drawn"),
      ("colour", svg(#"<circle cx="60" cy="60" r="9" fill="red"/>"#), "fill is black, white or none"),
      ("units", svg(#"<circle cx="60px" cy="60" r="9"/>"#), "cx isn't a number"),
      ("not finite", svg(#"<circle cx="1e400" cy="60" r="9"/>"#), "cx isn't a number"),
      ("outside the box", svg(#"<circle cx="60" cy="60" r="80"/>"#), "outside the 120"),
      ("transform", svg(#"<g transform="skewX(10)"><circle cx="60" cy="60" r="9"/></g>"#), "transform"),
      ("text", svg("hello"), "text"),
      ("viewBox", #"<svg viewBox="0 0 24 24"><circle cx="12" cy="12" r="9"/></svg>"#, "viewBox"),
      ("no svg", #"<circle cx="60" cy="60" r="9"/>"#, "starts with <svg"),
      ("nothing painted", svg(#"<circle cx="60" cy="60" r="9" fill="white"/>"#), "draws nothing"),
      ("path letter", svg(#"<path d="M0 0 X9 9"/>"#), "path d"),
      ("arc flag", svg(#"<path d="M10 10 A5 5 0 2 1 20 20"/>"#), "flags"),
      ("too large", svg(String(repeating: #"<circle cx="60" cy="60" r="9"/>"#, count: 300)), "bytes"),
      ("too many curves", svg(#"<path d="M20 20"# + String(repeating: " C100 20 20 100 60 60", count: 61) + #"" fill="none" stroke="black"/>"#), "more than 60 lines and curves"),
      ("a stray token after Z", svg(#"<path d="M10 10 L50 50 L10 50 Z x"/>"#), "\"x\" isn't a number or a command"),
      ("a number after Z", svg(#"<path d="M10 10 L50 50 L10 50 Z 5 5"/>"#), "a number follows Z"),
      ("too wide a stroke", svg(#"<line x1="20" y1="60" x2="100" y2="60" stroke="black" stroke-width="20"/>"#), "stroke-width is a number from 0 to 16"),
      ("its stroke outside the box", svg(#"<line x1="2" y1="60" x2="100" y2="60" stroke="black" stroke-width="8.5"/>"#), "outside the 120 × 120 box with its strokes"),
      ("too many elements", svg(String(repeating: "<g/>", count: 70)), "elements"),
      ("too deep", svg(String(repeating: "<g>", count: 9) + String(repeating: "</g>", count: 9)), "deeper"),
      ("not XML", svg("<circle cx=\"60\""), "well-formed"),
    ]
    for (label, text, expected) in cases {
      XCTAssertThrowsError(try DrawnSymbolOutline.make(text), label) { error in
        let said = (error as? DrawnSymbolProblem)?.description ?? "\(error)"
        XCTAssertTrue(said.contains(expected), "\(label): \(said)")
      }
    }
  }

  func testWhatTheSubsetTakes() throws {
    let text = #"""
      <?xml version="1.0"?>
      <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 120 120" width="120" height="120">
        <g fill="none" stroke="black" stroke-width="8.5" transform="translate(2 0) rotate(0 60 60)">
          <path d="M20 30 h20 v10 l5 5 L50,50 c1 2 3 4 5 6 s1 2 3 4 q2 2 4 4 t4 4 a5 5 0 0 1 10 10 Z"/>
          <rect x="20" y="70" width="30" height="20" rx="4"/>
          <ellipse cx="80" cy="80" rx="10" ry="6"/>
          <line x1="70" y1="20" x2="100" y2="20" stroke-linecap="butt"/>
          <polyline points="70,40 80,30 90,40"/>
          <polygon points="70 55 90 55 80 65" fill="black" fill-rule="evenodd"/>
        </g>
      </svg>
      """#
    let parts = try DrawnSymbolSVG.parse(text)
    XCTAssertEqual(parts.count, 7, "six strokes and the polygon's fill")
    XCTAssertEqual(parts.filter { if case .fill = $0.paint { true } else { false } }.count, 1)
  }

  // MARK: The outline

  /// A main line is SF Symbols' bar at each weight (`minus` at 100 pt), and a thinner one keeps its share.
  func testStrokesFollowTheWeight() throws {
    func height(_ width: String, _ weight: CGFloat) throws -> CGFloat {
      let svg = #"<svg viewBox="0 0 120 120"><line x1="20" y1="60" x2="100" y2="60" stroke="black" stroke-width="\#(width)" stroke-linecap="butt"/></svg>"#
      return try DrawnSymbolOutline.make(svg, weight: weight).boundingBoxOfPath.height
    }
    XCTAssertEqual(try height("8.74", 0), 8.74, accuracy: 0.01)
    XCTAssertEqual(try height("8.74", 0.4), 14.82, accuracy: 0.01, "bold")
    XCTAssertEqual(try height("8.74", -0.8), 2.78, accuracy: 0.01, "ultralight")
    XCTAssertEqual(try height("4.37", 0.4), 7.41, accuracy: 0.01, "half a main line stays half")
    XCTAssertEqual(DrawnSymbolWeight.strokeWidth(0.15), (8.74 + 10.95 * 0.15 / 0.23 - 8.74 * 0.15 / 0.23), accuracy: 0.01,
                   "between regular and medium")
  }

  /// White takes away what's under it, in the order written; written first, it takes nothing.
  func testWhiteErases() throws {
    let cut = #"<svg viewBox="0 0 120 120"><circle cx="60" cy="60" r="40"/><circle cx="60" cy="60" r="20" fill="white"/></svg>"#
    let hole = try DrawnSymbolOutline.make(cut)
    XCTAssertFalse(hole.contains(CGPoint(x: 60, y: 60)))
    XCTAssertTrue(hole.contains(CGPoint(x: 60, y: 30)))
    let before = #"<svg viewBox="0 0 120 120"><circle cx="60" cy="60" r="20" fill="white"/><circle cx="60" cy="60" r="40"/></svg>"#
    XCTAssertTrue(try DrawnSymbolOutline.make(before).contains(CGPoint(x: 60, y: 60)))
  }

  func testATransformedStrokeScalesItsWidth() throws {
    let svg = #"<svg viewBox="0 0 120 120"><g transform="scale(2)"><line x1="10" y1="30" x2="50" y2="30" stroke="black" stroke-linecap="butt"/></g></svg>"#
    XCTAssertEqual(try DrawnSymbolOutline.make(svg).boundingBoxOfPath.height, 17.48, accuracy: 0.01)
  }

  // MARK: Names and ids

  func testNamesAndIds() {
    XCTAssertEqual(DrawnSymbol.cleanName("  Tea\npot\u{200B} "), "Tea pot")
    XCTAssertEqual(DrawnSymbol.cleanName(String(repeating: "a", count: 80)).count, 60)
    XCTAssertEqual(DrawnSymbol.cleanName(" \u{200B}"), "Icon")
    let id = UUID()
    XCTAssertEqual(DrawnSymbol.id(from: DrawnSymbol.text(for: id)), id)
    XCTAssertNil(DrawnSymbol.id(from: id.uuidString), "uppercase isn't the form an icon names")
    XCTAssertNil(DrawnSymbol.id(from: "lock.fill"))
    XCTAssertEqual(IconSpec.drawn(DrawnSymbol.text(for: id)).name, "custom:\(DrawnSymbol.text(for: id))")
  }

  // MARK: The library and the catalog

  func testKeepingChecksAndTheCatalogFollows() async throws {
    let library = BrowserLibrary()
    library.feedsDrawnSymbolCatalog = true
    var changes = 0
    let token = NotificationCenter.default.addObserver(forName: DrawnSymbolCatalog.didChange, object: nil, queue: nil) { _ in changes += 1 }
    defer { NotificationCenter.default.removeObserver(token) }

    let bad = library.keepDrawnSymbol(DrawnSymbol(name: "Bad", svg: "<svg viewBox=\"0 0 120 120\"><script/></svg>"))
    XCTAssertThrowsError(try bad.get())
    XCTAssertEqual(library.drawnSymbols, [])

    let kept = try library.keepDrawnSymbol(DrawnSymbol(name: " Ring\n", svg: ring)).get()
    XCTAssertEqual(kept.name, "Ring")
    XCTAssertEqual(DrawnSymbolCatalog.symbol(kept.id), kept)
    XCTAssertNotNil(DrawnSymbolCatalog.outline(kept.id, weight: 0))
    await drainMain()
    XCTAssertGreaterThan(changes, 0, "what draws it hears of it")

    library.removeDrawnSymbol(id: kept.id)
    XCTAssertNil(DrawnSymbolCatalog.outline(kept.id, weight: 0), "gone: the caller shows its own icon")

    // A newer format is kept as it came, and not drawn.
    library.takeSyncedDrawnSymbol(DrawnSymbol(name: "Later", svg: "<svg2/>", format: 2))
    XCTAssertEqual(library.drawnSymbols.count, 1)
    XCTAssertNil(DrawnSymbolCatalog.outline(library.drawnSymbols[0].id, weight: 0))
  }

  /// A draft nobody used for a day goes; a drawing job keeps only its finished draft (`DewAgentDrawIconTests`).
  func testOldDraftsGo() {
    let old = DrawnSymbol(name: "Old", svg: ring, createdAt: Date(timeIntervalSince1970: 1_000))
    DrawnSymbolCatalog.addDraft(old, now: Date(timeIntervalSince1970: 1_000))
    let fresh = DrawnSymbol(name: "Fresh", svg: ring, createdAt: Date(timeIntervalSince1970: 1_000 + DrawnSymbolCatalog.draftLife + 1))
    DrawnSymbolCatalog.addDraft(fresh, now: fresh.createdAt)
    XCTAssertNil(DrawnSymbolCatalog.symbol(old.id))
    XCTAssertNotNil(DrawnSymbolCatalog.symbol(fresh.id))
  }

  /// At most `maxDrafts` (an outside agent can draw through `dew symbol draw`): the oldest go, never one a card holds.
  func testDraftsAreCappedButNotOneOnACard() {
    let start = Date(timeIntervalSince1970: 1_000)
    let onCard = DrawnSymbol(name: "On a card", svg: ring, createdAt: start)
    DrawnSymbolCatalog.addDraft(onCard, now: start)
    DrawnSymbolCatalog.hold(onCard.id)
    let more = (1...25).map { DrawnSymbol(name: "D\($0)", svg: ring, createdAt: start + Double($0)) }
    for draft in more { DrawnSymbolCatalog.addDraft(draft, now: draft.createdAt) }
    let left = ([onCard] + more).filter { DrawnSymbolCatalog.symbol($0.id) != nil }
    XCTAssertEqual(left.count, DrawnSymbolCatalog.maxDrafts)
    XCTAssertNotNil(DrawnSymbolCatalog.symbol(onCard.id), "the one on a card stays")
    XCTAssertNotNil(DrawnSymbolCatalog.symbol(more.last!.id), "the newest stay")
    XCTAssertNil(DrawnSymbolCatalog.symbol(more[0].id), "the oldest went")
    // Past its day too, until the card is answered.
    DrawnSymbolCatalog.addDraft(DrawnSymbol(name: "Later", svg: ring), now: start + DrawnSymbolCatalog.draftLife + 60)
    XCTAssertNotNil(DrawnSymbolCatalog.symbol(onCard.id))
    DrawnSymbolCatalog.release(onCard.id)
    DrawnSymbolCatalog.addDraft(DrawnSymbol(name: "Later still", svg: ring), now: start + DrawnSymbolCatalog.draftLife + 61)
    XCTAssertNil(DrawnSymbolCatalog.symbol(onCard.id), "then it goes")
  }

  /// A sync bringing 200 symbols in, even one at a time, checks each source once (a whole parse each, on the main
  /// thread), not every symbol again with each one: 200 checks, not 20,100.
  func testManySymbolsCheckEachSourceOnce() async {
    let library = BrowserLibrary()
    library.feedsDrawnSymbolCatalog = true
    // Near the subset's limits: 58 segments of long numbers, each drawing its own.
    func drawing(_ n: Int) -> String {
      let points = (0..<58).map { i in
        String(format: "L%.9f %.9f", 20 + Double((i * 7 + n) % 80), 20 + Double((i * 13 + n) % 80))
      }
      return #"<svg viewBox="0 0 120 120"><path d="M20.000000001 20.000000001 "# + points.joined(separator: " ")
        + #"" fill="none" stroke="black" stroke-linejoin="round" stroke-linecap="round"/></svg>"#
    }
    let symbols = (0..<200).map { DrawnSymbol(name: "S\($0)", svg: drawing($0)) }
    XCTAssertTrue(symbols[0].isDrawable, "a drawing the checks take")
    let started = Date()
    for symbol in symbols { library.takeSyncedDrawnSymbol(symbol) }
    let took = Date().timeIntervalSince(started)
    XCTAssertEqual(DrawnSymbolCatalog.checks, 200, "each source checked once")
    XCTAssertLessThan(took, 3, "200 one at a time on the main thread: \(took) s")
    // A sync's batch: one change, its new sources checked once.
    let batch = (200..<210).map { DrawnSymbol(name: "S\($0)", svg: drawing($0)) }
    library.takeSyncedDrawnSymbols(batch, deleting: [symbols[0].id])
    XCTAssertEqual(DrawnSymbolCatalog.checks, 210)
    XCTAssertEqual(library.drawnSymbols.count, 209)
    XCTAssertNil(DrawnSymbolCatalog.lookUp(symbols[0].id), "the deleted one went")
    XCTAssertEqual(DrawnSymbolCatalog.lookUp(batch[0].id)?.isDrawable, true)
    await DrawnSymbolCatalog.settle()
  }

  func testDraftsAreDrawnButNotKept() async {
    let draft = DrawnSymbol(name: "Draft", svg: ring)
    DrawnSymbolCatalog.addDraft(draft)
    XCTAssertTrue(DrawnSymbolCatalog.isDraft(draft.id))
    let made = await DrawnSymbolCatalog.outlineMade(draft.id, weight: 0)
    XCTAssertNotNil(made)
    let library = BrowserLibrary()
    XCTAssertEqual(library.drawnSymbols, [])
    DrawnSymbolCatalog.removeDrafts([draft.id])
    XCTAssertNil(DrawnSymbolCatalog.symbol(draft.id))
  }

  /// An outline is made off the main thread (a drawing within every limit can still take tenths of a second to stroke,
  /// and a synced one is anyone's): nil at first, `didChange` once it's made, then there.
  func testOutlinesAreMadeOffTheMainThread() async {
    let draft = DrawnSymbol(name: "Draft", svg: ring)
    DrawnSymbolCatalog.addDraft(draft)
    var heard = false
    let token = NotificationCenter.default.addObserver(forName: DrawnSymbolCatalog.didChange, object: nil, queue: nil) { _ in heard = true }
    defer { NotificationCenter.default.removeObserver(token) }
    XCTAssertNil(DrawnSymbolCatalog.outline(draft.id, weight: 0.4), "not made yet: the caller draws its own icon")
    heard = false
    let made = await DrawnSymbolCatalog.outlineMade(draft.id, weight: 0.4)
    XCTAssertNotNil(made)
    await drainMain()
    XCTAssertTrue(heard, "what draws it hears it's ready")
    XCTAssertNotNil(DrawnSymbolCatalog.outline(draft.id, weight: 0.4), "kept")
  }

  /// Pending isn't missing: a caller holds the slot for one being made, and draws its own icon for one that isn't here.
  /// The library's symbols start at regular as they load or sync, so most are made before the first frame.
  func testPendingMissingAndStartedOnLoad() async {
    let library = BrowserLibrary()
    library.feedsDrawnSymbolCatalog = true
    let synced = DrawnSymbol(name: "Ring", svg: ring)
    library.takeSyncedDrawnSymbol(synced)
    if case .missing = DrawnSymbolCatalog.state(UUID(), weight: 0) {} else { XCTFail("an id that isn't here is missing") }
    await DrawnSymbolCatalog.settle()
    if case .ready = DrawnSymbolCatalog.state(synced.id, weight: 0) {} else { XCTFail("regular was made as it loaded") }
    if case .ready = DrawnSymbolCatalog.state(synced.id, weight: 0.3) {} else { XCTFail("semibold too: the title pill's") }
    if case .pending = DrawnSymbolCatalog.state(synced.id, weight: 0.4) {} else { XCTFail("bold, which nothing warms, is made when asked") }
    await DrawnSymbolCatalog.settle()
    if case .ready = DrawnSymbolCatalog.state(synced.id, weight: 0.4) {} else { XCTFail("then ready") }
    let later = DrawnSymbol(name: "Later", svg: "<svg2/>", format: 2)
    library.takeSyncedDrawnSymbol(later)
    if case .missing = DrawnSymbolCatalog.state(later.id, weight: 0) {} else { XCTFail("a newer format is missing, not pending") }
  }

  /// A symbol replaced while its outline is made (drawn again under its id, or synced): the old outline isn't kept for
  /// it, and the new source's is made.
  func testAReplacedSymbolKeepsNoOldOutline() async {
    let first = DrawnSymbol(name: "Ring", svg: ring)
    DrawnSymbolCatalog.addDraft(first)
    _ = DrawnSymbolCatalog.state(first.id, weight: 0.4)
    var second = first
    second.svg = #"<svg viewBox="0 0 120 120"><circle cx="60" cy="60" r="20" fill="none" stroke="black"/></svg>"#
    DrawnSymbolCatalog.addDraft(second)
    await DrawnSymbolCatalog.settle()
    XCTAssertFalse(DrawnSymbolCatalog.hasOutline(first.id, svg: first.svg, weight: 0.4), "the old source's outline went")
    let made = await DrawnSymbolCatalog.outlineMade(first.id, weight: 0.4)
    XCTAssertEqual(made?.boundingBoxOfPath.width ?? 0, 40 + 8.74 * 14.82 / 8.74, accuracy: 0.5, "the new one's")
  }

  /// The slot held while an outline is made is the size it will be, near enough.
  func testTheEstimateIsCloseToTheOutline() throws {
    for weight: CGFloat in [0, 0.3, 0.62] {
      let estimate = try XCTUnwrap(DrawnSymbolOutline.estimatedBox(ring, weight: weight))
      let box = try DrawnSymbolOutline.make(ring, weight: weight).boundingBoxOfPath
      XCTAssertEqual(estimate.width, box.width, accuracy: 1, "\(weight)")
      XCTAssertEqual(estimate.height, box.height, accuracy: 1, "\(weight)")
    }
  }

  /// What sizes itself to a drawn icon (a top bar button's width) holds its slot at the estimate while the outline is made,
  /// then takes the outline's frame: for real drawings, at 16 pt at 2x, within a pixel of each other, so nothing shifts.
  func testTheHeldSlotDoesntShiftTheLayout() throws {
    let drawings = [
      #"<svg viewBox="0 0 120 120"><path d="M34 46 H82 C88 62 88 80 76 92 H40 C28 80 28 62 34 46 Z" fill="none" stroke="black" stroke-width="8.5"/><path d="M46 46 C46 34 70 34 70 46" fill="none" stroke="black" stroke-width="8.5"/><circle cx="58" cy="24" r="5" fill="black"/><path d="M31 76 C22 72 16 64 12 50" fill="none" stroke="black" stroke-width="8.5"/><path d="M86 56 C106 54 106 80 82 82" fill="none" stroke="black" stroke-width="8.5"/></svg>"#,
      #"<svg viewBox="0 0 120 120"><g fill="none" stroke="black" stroke-width="8.5"><path d="M58 14 V74 H22 Z"/><path d="M68 26 C84 40 92 56 94 74 H68 Z"/><path d="M12 86 H108 L100 98 C98 102 95 104 90 104 H30 C25 104 22 102 20 98 Z"/></g></svg>"#,
      #"<svg viewBox="0 0 120 120"><g fill="none" stroke="black" stroke-width="8.5"><path d="M60 12 C74 12 80 26 84 40 C88 52 98 60 98 78 C98 96 82 108 60 108 C38 108 22 96 22 78 C22 60 32 52 36 40 C40 26 46 12 60 12 Z"/></g><circle cx="60" cy="78" r="15" fill="black"/></svg>"#,
      ring,
    ]
    func frame(_ box: CGRect) -> CGSize {
      let k: CGFloat = 16 / 100, scale: CGFloat = 2
      return CGSize(width: ((k * box.width * scale) - 0.0001).rounded(.up) / scale, height: ((k * box.height * scale) - 0.0001).rounded(.up) / scale)
    }
    for (i, svg) in drawings.enumerated() {
      for weight: CGFloat in [0, 0.23, 0.3] {
        let held = frame(try XCTUnwrap(DrawnSymbolOutline.estimatedBox(svg, weight: weight)))
        let drawn = frame(try DrawnSymbolOutline.make(svg, weight: weight).boundingBoxOfPath)
        XCTAssertEqual(held.width, drawn.width, accuracy: 0.5, "drawing \(i) at \(weight)")
        XCTAssertEqual(held.height, drawn.height, accuracy: 0.5, "drawing \(i) at \(weight)")
      }
    }
  }

  /// The box is checked at regular, what keeping checks: a lighter weight's thinner lines don't let a drawing past it.
  func testTheBoxIsRegularsCheck() {
    let low = #"<svg viewBox="0 0 120 120"><line x1="10" y1="115" x2="110" y2="115" stroke="black" stroke-width="12"/></svg>"#
    XCTAssertThrowsError(try DrawnSymbolOutline.make(low, weight: 0))
    XCTAssertNoThrow(try DrawnSymbolOutline.make(low, weight: -0.4), "drawn (clipped) at light, as at heavier weights")
    XCTAssertThrowsError(try BrowserLibrary().keepDrawnSymbol(DrawnSymbol(name: "Low", svg: low)).get(), "but never kept")
  }

  /// A worst-case drawing (one path of 432 crossing curves, 7.9 KB) took 1.7 to 4.2 s to stroke on the main thread: it's
  /// refused at once now, and the worst still allowed (60 crossing curves, the widest stroke, at black) is made off it.
  func testTheWorstDrawingsDontFreezeDew() async throws {
    var d = "M10 10"
    var c = 0
    while d.utf8.count < 7850 { d += "C120 0 0 120 \(c % 110 + 5) \((c * 7) % 110 + 5)"; c += 1 }
    let review = #"<svg viewBox="0 0 120 120"><path d=""# + d + #"" fill="none" stroke="black" stroke-width="7"/></svg>"#
    let start = Date()
    XCTAssertThrowsError(try DrawnSymbolSVG.parse(review))
    XCTAssertLessThan(Date().timeIntervalSince(start), 0.5, "refused before any stroking")
    var worst = "M20 20"
    for i in 0..<59 { worst += "C100 20 20 100 \(i % 80 + 20) \((i * 7) % 80 + 20)" }
    let symbol = DrawnSymbol(name: "Worst", svg: #"<svg viewBox="0 0 120 120"><path d=""# + worst + #"" fill="none" stroke="black" stroke-width="16"/></svg>"#)
    DrawnSymbolCatalog.addDraft(symbol)
    XCTAssertNil(DrawnSymbolCatalog.outline(symbol.id, weight: 0.62), "never made on the main thread")
    let made = await DrawnSymbolCatalog.outlineMade(symbol.id, weight: 0.62)
    XCTAssertNotNil(made)
  }

  /// Past 200, the oldest ones nothing uses go; one in use stays.
  func testTheOldestUnusedGoPastTheCap() throws {
    let library = BrowserLibrary()
    let start = Date(timeIntervalSince1970: 1_000_000)
    var made: [DrawnSymbol] = []
    for i in 0..<BrowserLibrary.maxDrawnSymbols {
      made.append(DrawnSymbol(name: "S\(i)", svg: ring, createdAt: start.addingTimeInterval(Double(i))))
    }
    library.restoreDrawnSymbols(made)
    library.drawnSymbolInUse = { $0 == made[0].id }
    _ = try library.keepDrawnSymbol(DrawnSymbol(name: "New", svg: ring, createdAt: start.addingTimeInterval(1_000))).get()
    XCTAssertEqual(library.drawnSymbols.count, BrowserLibrary.maxDrawnSymbols)
    XCTAssertNotNil(library.drawnSymbol(withID: made[0].id), "in use: kept")
    XCTAssertNil(library.drawnSymbol(withID: made[1].id), "the oldest unused went")
  }

  // MARK: A command's icon (`CommandIcon.custom`)

  /// A command's icon names a drawn symbol by id: drawn and named while this Mac has it, a draft included; checked when
  /// it's set; looked up from any thread (`ButtonLayout`'s edits name icons off the main actor).
  func testACommandsIconCanBeADrawnSymbol() async throws {
    let library = BrowserLibrary()
    library.feedsDrawnSymbolCatalog = true
    let kept = try library.keepDrawnSymbol(DrawnSymbol(name: "Ring", svg: ring)).get()
    let id = DrawnSymbol.text(for: kept.id)
    XCTAssertEqual(CommandIcons.spec(.custom(id)), .drawn(id))
    XCTAssertEqual(CommandIcons.describe(.custom(id)), "Ring (drawn)")
    XCTAssertEqual(try CommandIcons.check("custom:\(id.uppercased())"), .custom(id), "an id as typed, any case")
    let draft = DrawnSymbol(name: "Kite", svg: ring)
    DrawnSymbolCatalog.addDraft(draft)
    XCTAssertEqual(try CommandIcons.check("custom:\(DrawnSymbol.text(for: draft.id))"), .custom(DrawnSymbol.text(for: draft.id)), "a draft")

    let missing = UUID().uuidString.lowercased()
    XCTAssertNil(CommandIcons.spec(.custom(missing)), "not synced yet: the command keeps Dew's icon")
    XCTAssertEqual(CommandIcons.describe(.custom(missing)), "a drawn symbol")
    XCTAssertThrowsError(try CommandIcons.check("custom:\(missing)")) {
      XCTAssertEqual(($0 as? CommandIconProblem)?.message, "There's no drawn icon custom:\(missing) on this Mac.")
    }
    let later = DrawnSymbol(name: "Later", svg: "<svg2/>", format: 2)
    library.takeSyncedDrawnSymbol(later)
    XCTAssertNil(CommandIcons.spec(.custom(DrawnSymbol.text(for: later.id))), "a newer format isn't drawn")
    XCTAssertThrowsError(try CommandIcons.check("custom:\(DrawnSymbol.text(for: later.id))"))

    let offMain = await Task.detached { CommandIcons.describe(.custom(id)) }.value
    XCTAssertEqual(offMain, "Ring (drawn)")
  }

  /// A symbol that arrives after the icon naming it redraws what draws command icons.
  func testASymbolArrivingRedrawsCommandIcons() async throws {
    var heard = 0
    let token = NotificationCenter.default.addObserver(forName: CommandIcons.changed, object: nil, queue: nil) { _ in heard += 1 }
    defer { NotificationCenter.default.removeObserver(token) }
    let library = BrowserLibrary()
    library.feedsDrawnSymbolCatalog = true
    library.takeSyncedDrawnSymbol(DrawnSymbol(name: "Ring", svg: ring))
    await drainMain()
    XCTAssertGreaterThan(heard, 0)
    // The outlines `take` started post when they finish: all of them in, and their post, before the burst is counted.
    await DrawnSymbolCatalog.settle()
    await drainMain()

    // Many changes in one turn (a library load starts an outline per symbol) post once: each post redraws every listener.
    heard = 0
    for n in 0..<5 { DrawnSymbolCatalog.addDraft(DrawnSymbol(name: "D\(n)", svg: ring)) }
    await drainMain()
    XCTAssertEqual(heard, 1, "one redraw for the burst")

    // A copy of the library (a check, a test, an import) never replaces what the app's draws from.
    let copy = BrowserLibrary()
    copy.restoreDrawnSymbols([])
    XCTAssertEqual(DrawnSymbolCatalog.symbol(library.drawnSymbols[0].id)?.name, "Ring")
  }

  // MARK: Storage
  // MARK: Storage

  func testSymbolsAreSavedAndComeBack() async throws {
    let db = try AppDatabase.inMemory()
    let library = BrowserLibrary()
    let store = SessionStore(database: db, library: library)
    store.startAutosave()
    let a = try library.keepDrawnSymbol(DrawnSymbol(name: "Ring", svg: ring, by: DrawnSymbol.agentMaker)).get()
    let b = try library.keepDrawnSymbol(DrawnSymbol(name: "Dot", svg: #"<svg viewBox="0 0 120 120"><circle cx="60" cy="60" r="9"/></svg>"#,
                                                    by: "you")).get()
    store.flushSynchronously()
    await store.waitForWrites()

    let loaded = try SessionStore.loadLibrary(from: db)
    XCTAssertEqual(Set(loaded.drawnSymbols), Set([a, b]))

    library.removeDrawnSymbol(id: a.id)
    store.flushSynchronously()
    await store.waitForWrites()
    let count = try await db.writer.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM drawnSymbol") }
    XCTAssertEqual(count, 1)
  }
}

/// Drawn symbols between two Macs (live sync's `symbol` records).
@MainActor
final class DrawnSymbolLiveSyncTests: XCTestCase {
  private var server: FakeLiveServer!
  private var a: LiveMac!
  private var b: LiveMac!
  private let ring = #"<svg viewBox="0 0 120 120"><circle cx="60" cy="60" r="40" fill="none" stroke="black"/></svg>"#

  override func setUp() async throws {
    server = FakeLiveServer()
    a = await LiveMac("mac-a", server: server)
    b = await LiveMac("mac-b", server: server)
  }

  override func tearDown() {
    DrawnSymbolCatalog.reset()
    super.tearDown()
  }

  func testASymbolReachesTheOtherMacAsSource() async throws {
    try await a.start()
    try await b.start()
    let made = try a.library.keepDrawnSymbol(DrawnSymbol(name: "Ring", svg: ring)).get()
    try await a.round()
    try await b.round()
    XCTAssertEqual(b.library.drawnSymbols, a.library.drawnSymbols)
    let row = try XCTUnwrap(server.row(LiveSyncRecords.symbol, made.id.uuidString))
    XCTAssertEqual(Set(row.fields.keys), ["name", "svg", "format", "by", "created"], "its source, never a drawing")

    b.library.removeDrawnSymbol(id: made.id)
    try await b.round()
    try await a.round()
    XCTAssertEqual(a.library.drawnSymbols, [])
    XCTAssertFalse(a.live.state.hasPending)
    XCTAssertFalse(b.live.state.hasPending)
  }

  /// A record that comes in is as untrusted as a fresh drawing: kept as it came (so it goes back unchanged), never drawn
  /// unless it passes the checks here.
  func testAnIncomingSymbolIsCheckedBeforeItsDrawn() async throws {
    try await b.start()
    let hostile = UUID(), later = UUID()
    server.inject(LiveSyncRecords.symbol, hostile.uuidString, device: "mac-x", create: true,
                  fields: ["name": "Hi", "svg": "<svg viewBox=\"0 0 120 120\"><image href=\"file:///etc/passwd\"/></svg>", "format": 1,
                           "by": DrawnSymbol.agentMaker, "created": 1])
    server.inject(LiveSyncRecords.symbol, later.uuidString, device: "mac-new", create: true,
                  fields: ["name": "Later", "svg": "<svg2/>", "format": 2, "by": DrawnSymbol.agentMaker, "created": 2])
    // The server checks a record's field names, not their types: a number no Int holds must not trap.
    let huge = UUID()
    server.inject(LiveSyncRecords.symbol, huge.uuidString, device: "mac-x", create: true,
                  fields: ["name": "Huge", "svg": ring, "format": 1e300, "by": DrawnSymbol.agentMaker, "created": 3])
    // Still sealed (kept as it came by a build that didn't know drawn symbols): it waits, never taken as its text.
    let sealed = UUID()
    server.inject(LiveSyncRecords.symbol, sealed.uuidString, device: "mac-x", create: true,
                  fields: ["name": "e1.abcdefghijklmnop.AAAAAAAA", "svg": "e1.abcdefghijklmnop.AAAAAAAAAAAA", "format": 1, "by": DrawnSymbol.agentMaker,
                           "created": 4])
    // Who drew it is one of three words, never an outside agent's name.
    let named = UUID()
    server.inject(LiveSyncRecords.symbol, named.uuidString, device: "mac-x", create: true,
                  fields: ["name": "Agent's", "svg": ring, "format": 1, "by": "Claude Code", "created": 5])
    try await b.round()
    XCTAssertNil(b.library.drawnSymbol(withID: sealed), "sealed text is never a symbol")
    XCTAssertTrue(b.live.state.unapplied.contains(LiveRecordKey(LiveSyncRecords.symbol, sealed.uuidString).string), "it waits")
    XCTAssertEqual(b.library.drawnSymbol(withID: named)?.by, "agent")
    b.library.removeDrawnSymbol(id: named)
    XCTAssertEqual(b.library.drawnSymbol(withID: huge)?.format, 1_000, "clamped, so not drawn")
    b.library.removeDrawnSymbol(id: huge)
    XCTAssertEqual(Set(b.library.drawnSymbols.map(\.id)), [hostile, later])
    let hostileOutline = await DrawnSymbolCatalog.outlineMade(hostile, weight: 0)
    let laterOutline = await DrawnSymbolCatalog.outlineMade(later, weight: 0)
    XCTAssertNil(hostileOutline)
    XCTAssertNil(laterOutline)
  }

  /// A Mac whose build had no drawn symbols took the records in and left them. Updated, it applies them rather than
  /// taking them for symbols deleted here (which would delete them on every Mac).
  func testAMacThatUpdatesKeepsTheSymbolsItSawBefore() async throws {
    try await a.start()
    try await b.start()
    let made = try a.library.keepDrawnSymbol(DrawnSymbol(name: "Ring", svg: ring)).get()
    try await a.round()
    try await b.round()
    b.session.flushSynchronously()
    await b.session.waitForWrites()
    try await b.database.writer.write { db in
      try db.execute(sql: "DELETE FROM drawnSymbol")
      try AppDatabase.applyLearnedRecords(db, keys: AppDatabase.drawnSymbolRecordKeys)
    }
    try await b.relaunch()
    try await b.round()
    try await a.round()
    XCTAssertEqual(b.library.drawnSymbols.map(\.id), [made.id])
    XCTAssertNil(server.row(LiveSyncRecords.symbol, made.id.uuidString)?.deletedAt)
  }
}
