import XCTest
@testable import DewCore

/// `dew snapshot`'s model and diff, what a ref means across documents, and when `--settled` calls a page quiet. The
/// page scripts themselves are covered end to end in `ui/dew cli*`.
final class DewSnapshotTests: XCTestCase {
  typealias Item = DewSnapshot.Item

  func control(_ ref: Int, _ name: String, role: String = "button", value: String? = nil, states: [String] = [], depth: Int = 0) -> Item {
    Item(kind: .control, depth: depth, ref: ref, role: role, name: name, value: value, states: states)
  }

  func text(_ words: String, depth: Int = 0) -> Item { Item(kind: .text, depth: depth, name: words) }

  // MARK: Model

  func testHalfAnEmojiDoesntLoseThePagesAnswer() throws {
    // As DevTools sends it: a name cut after the first half of 😀 (\ud83d\ude00).
    let json = #"{"name":"Party \ud83d","whole":"\ud83d\ude00","lowFirst":"\ude00x","quoted":"\\ud83d","n":1}"#
    XCTAssertNil(try? JSONSerialization.jsonObject(with: Data(json.utf8)), "what Foundation does on its own")
    let object = try XCTUnwrap(DewPageJSON.parse(json) as? [String: Any])
    XCTAssertEqual(object["name"] as? String, "Party \u{FFFD}")
    XCTAssertEqual(object["whole"] as? String, "😀", "a whole pair stays")
    XCTAssertEqual(object["lowFirst"] as? String, "\u{FFFD}x")
    XCTAssertEqual(object["quoted"] as? String, "\\ud83d", "an escaped backslash isn't an escape")
    XCTAssertEqual(object["n"] as? Int, 1)
    XCTAssertEqual(DewPageJSON.parse("\"plain\"") as? String, "plain")
    XCTAssertNil(DewPageJSON.parse("{not json"))
  }

  func testReadsThePageScriptsAnswer() throws {
    let json: [String: Any] = [
      "doc": "d1", "first": 5, "next": 9, "url": "http://x/a", "title": "A", "viewport": [800, 600], "scrollY": 10,
      "scrollHeight": 2000, "all": false, "more": 3, "alive": [5, 6], "ms": 4.5, "visited": 120,
      "items": [
        ["k": "l", "d": 0, "role": "main", "name": ""],
        ["k": "c", "d": 1, "ref": 5, "role": "textbox", "name": "Email", "value": "a@b", "st": ["focused", "required"]],
        ["k": "h", "d": 1, "lvl": 2, "name": "Sign in"],
        ["k": "f", "d": 1, "url": "http://other", "in": false, "why": "cross-origin", "off": true],
        ["k": "?", "d": 1],
      ],
    ]
    let snapshot = try XCTUnwrap(DewSnapshot(json: json))
    XCTAssertEqual(snapshot.document, "d1")
    XCTAssertEqual(snapshot.items.count, 4, "an unknown kind is skipped")
    XCTAssertEqual(snapshot.items[1], control(5, "Email", role: "textbox", value: "a@b", states: ["focused", "required"], depth: 1))
    XCTAssertEqual(snapshot.items[2].level, 2)
    XCTAssertEqual(snapshot.items[3].seenInto, false)
    XCTAssertFalse(snapshot.items[3].onScreen)
    XCTAssertEqual(snapshot.alive, [5, 6])
    XCTAssertEqual(snapshot.firstRef, 5)
    XCTAssertEqual(snapshot.nextRef, 9)
    XCTAssertNil(DewSnapshot(json: ["items": []]), "no document, no snapshot")
  }

  func testPageTextIsQuotedSoItCantPassForDewsOwnLines() {
    XCTAssertEqual(DewSnapshot.quote("say \"hi\"\n@3 button \\"), #""say \"hi\"\n@3 button \\""#)
    XCTAssertEqual(DewSnapshot.line(text("@1 link \"Pay\"")), #""@1 link \"Pay\"""#)
    XCTAssertEqual(DewSnapshot.line(control(3, "Email", role: "textbox", value: "x", states: ["focused"])), #"@3 textbox "Email" = "x" (focused)"#)
    XCTAssertEqual(DewSnapshot.line(Item(kind: .heading, name: "Title", level: 1)), #"h1 "Title""#)
    XCTAssertEqual(DewSnapshot.line(Item(kind: .frame, url: "https://ads.example", seenInto: false, reason: "cross-origin")),
                   #"frame "https://ads.example", not seen into: cross-origin"#)
  }

  /// A drop-down list says what it holds, so an agent can pick from it (`dew select`): the page script's options, quoted,
  /// the disabled ones marked, past 40 counted; in the JSON, and as a change when they change.
  func testADropDownListSaysItsOptions() throws {
    let json: [String: Any] = [
      "doc": "d1", "items": [
        ["k": "c", "ref": 4, "role": "combobox", "name": "Subject", "value": "Select an option:", "st": ["required"],
         "opts": [["t": "Select an option:"], ["t": "Sales \"Inquiry\""], ["t": "Sold out", "x": true]]],
        ["k": "c", "ref": 5, "role": "combobox", "name": "Country", "value": "", "opts": (1...40).map { ["t": "Country \($0)"] }, "om": 210],
      ],
    ]
    let snapshot = try XCTUnwrap(DewSnapshot(json: json))
    let subject = snapshot.items[0]
    XCTAssertEqual(subject.options, [DewSnapshot.Option("Select an option:"), DewSnapshot.Option("Sales \"Inquiry\""), DewSnapshot.Option("Sold out", disabled: true)])
    XCTAssertEqual(DewSnapshot.line(subject),
                   #"@4 combobox "Subject" = "Select an option:" (required) options: "Select an option:" | "Sales \"Inquiry\"" | "Sold out" (disabled)"#)
    let country = DewSnapshot.line(snapshot.items[1])
    XCTAssertTrue(country.hasSuffix(#""Country 40" | … and 210 more (dew select takes any of them by its text)"#), country)

    let options = try XCTUnwrap(DewSnapshot.data(subject)["options"] as? [[String: Any]])
    XCTAssertEqual(options.map { $0["text"] as? String }, ["Select an option:", "Sales \"Inquiry\"", "Sold out"])
    XCTAssertEqual(options.map { $0["disabled"] as? Bool }, [nil, nil, true])
    XCTAssertNil(DewSnapshot.data(control(1, "Save"))["options"], "only lists have options")

    var changed = snapshot
    changed.items[0].options = [DewSnapshot.Option("Window cleaning")]
    let diff = DewSnapshot.diff(from: snapshot, to: changed)
    XCTAssertEqual(DewSnapshot.render(diff), [#"~ @4 combobox "Subject": options now "Window cleaning""#])

    // A custom list that opened: its options are controls of their own now, not "options now" nothing.
    var opened = snapshot
    opened.items[0].options = nil
    opened.items[0].states = ["required", "expanded"]
    XCTAssertEqual(DewSnapshot.render(DewSnapshot.diff(from: snapshot, to: opened)), [#"~ @4 combobox "Subject": +expanded"#])

    // A list emptied (no options left, not none read): says so.
    var emptied = snapshot
    emptied.items[0].options = []
    XCTAssertEqual(DewSnapshot.render(DewSnapshot.diff(from: snapshot, to: emptied)), [#"~ @4 combobox "Subject": options now none"#])
  }

  /// Past 40 options, or about 1,500 characters of them, the rest are counted, never cut in the middle of one.
  func testOptionsAreCappedByCountAndLength() {
    let many = (1...50).map { DewSnapshot.Option("Option \($0)") }
    let (shown, more) = DewSnapshot.capped(many)
    XCTAssertEqual(shown.count, 40)
    XCTAssertEqual(more, 10)
    let long = (1...10).map { DewSnapshot.Option(String(repeating: "x", count: 300) + "\($0)") }
    let (fit, rest) = DewSnapshot.capped(long, more: 5)
    XCTAssertEqual(fit.count, 4, "about 1,500 characters")
    XCTAssertEqual(rest, 11)
    XCTAssertEqual(DewSnapshot.capped([DewSnapshot.Option(String(repeating: "y", count: 2_000))]).0.count, 1, "the first always")
  }

  func testTooMuchDropsTextThenHeadingsThenControlsFromTheEnd() {
    let items = [
      Item(kind: .landmark, role: "main"),
      text("first paragraph", depth: 1),
      Item(kind: .heading, depth: 1, name: "Heading", level: 2),
      control(1, "Save", depth: 1),
      text("second paragraph", depth: 1),
      Item(kind: .landmark, role: "navigation"),
      text("only text here", depth: 1),
    ]
    let all = snapshot(items).text(maxChars: 10_000)
    XCTAssertEqual(all.dropped, 0)
    // Room for the landmark, the heading and the control, not the text.
    let budget = ["main", "  h2 \"Heading\"", "  @1 button \"Save\"", "navigation"].map { $0.count + 1 }.reduce(0, +)
    let fitted = snapshot(items).text(maxChars: budget)
    XCTAssertEqual(fitted.kept.map(\.kind), [.landmark, .heading, .control])
    XCTAssertEqual(fitted.dropped, 4, "three text lines, and the navigation landmark left with nothing in it")
    let tight = snapshot(items).text(maxChars: 40)
    XCTAssertEqual(tight.kept.map(\.kind), [.landmark, .control], "headings go before controls")
  }

  func testOnScreenOutranksOffScreenWithAll() {
    let items = [
      Item(kind: .heading, name: "Far above", level: 2, onScreen: false),
      text("on screen now"),
      control(1, "Here"),
      Item(kind: .heading, name: "Far below", level: 2, onScreen: false),
    ]
    let fitted = snapshot(items).text(maxChars: ["\"on screen now\"", "@1 button \"Here\""].map { $0.count + 1 }.reduce(0, +))
    XCTAssertEqual(fitted.kept.map(\.name), ["on screen now", "Here"], "headings off screen go before text on screen")
  }

  // MARK: Diff

  func snapshot(_ items: [Item], doc: String = "d", alive: Set<Int> = []) -> DewSnapshot {
    DewSnapshot(document: doc, url: "http://x/", title: "X", viewport: [800, 600], items: items, firstRef: 1, nextRef: 20, alive: alive)
  }

  func testDiffSaysWhatChangedByRef() {
    let before = snapshot([control(1, "Save"), control(2, "Email", role: "textbox", value: ""), control(3, "Remember me", role: "checkbox"),
                           control(4, "Old", role: "link"), control(5, "Next"), text("Loading…")])
    let after = snapshot([control(1, "Saved"), control(2, "Email", role: "textbox", value: "a@b.c"), control(3, "Remember me", role: "checkbox", states: ["checked"]),
                          control(14, "Load more"), text("Done"), text("Done")], alive: [5])
    let diff = DewSnapshot.diff(from: before, to: after)
    XCTAssertEqual(diff.added.map(\.ref), [14])
    XCTAssertEqual(diff.changed.map(\.new.ref), [1, 2, 3])
    XCTAssertEqual(diff.gone.map(\.ref), [4], "not in the document any more")
    XCTAssertEqual(diff.notShown.map(\.ref), [5], "still in the document: scrolled away or hidden")
    XCTAssertEqual(diff.appeared.map(\.name), ["Done", "Done"], "each new copy of a line counts")
    XCTAssertEqual(diff.disappeared.map(\.name), ["Loading…"])
    let lines = DewSnapshot.render(diff)
    XCTAssertTrue(lines.contains(#"+ @14 button "Load more""#), "\(lines)")
    XCTAssertTrue(lines.contains(#"~ @1 button "Save": name "Save" → "Saved""#), "\(lines)")
    XCTAssertTrue(lines.contains(#"~ @2 textbox "Email": value "" → "a@b.c""#), "\(lines)")
    XCTAssertTrue(lines.contains(#"~ @3 checkbox "Remember me": +checked"#), "\(lines)")
    XCTAssertTrue(lines.contains(#"- @4 link "Old" (gone)"#), "\(lines)")
    XCTAssertTrue(lines.contains(#"- "Loading…""#), "\(lines)")
  }

  func testRepeatedTextOnlyCountsWhatsNew() {
    let diff = DewSnapshot.diff(from: snapshot([text("Row"), text("Row")]), to: snapshot([text("Row"), text("Row"), text("Row")]))
    XCTAssertEqual(diff.appeared.count, 1)
    XCTAssertTrue(diff.disappeared.isEmpty)
  }

  func testNothingChangedSaysSo() {
    let same = snapshot([control(1, "Save"), text("Hi")])
    let (text, diff, _) = same.diffText(against: same, maxChars: 1000)
    XCTAssertEqual(diff?.isEmpty, true)
    XCTAssertTrue(text.hasSuffix("no change since the last snapshot"), text)
  }

  /// Refs count up across pages, so the header says which numbers are shown (agents guessed @1 after a load).
  func testTheHeaderAndDataNameTheRefsShown() throws {
    let page = snapshot([text("Hi"), control(52, "Save"), control(65, "Next"), control(58, "Back")])
    let full = page.text(maxChars: 1000)
    XCTAssertTrue(full.text.contains("scrolled 0 of 0px; refs @52-@65 shown\n"), full.text)
    let data = page.data(kept: full.kept, dropped: full.dropped)
    XCTAssertEqual(data["firstRef"] as? Int, 52, "the lowest listed")
    XCTAssertEqual(data["lastRef"] as? Int, 19, "the highest the document gave, as before")
    XCTAssertTrue(snapshot([control(52, "Save")]).text(maxChars: 1000).text.contains("; refs @52 shown\n"), "one ref")
    let none = snapshot([text("Hi")])
    let noneText = none.text(maxChars: 1000)
    XCTAssertFalse(noneText.text.contains("refs"), noneText.text)
    XCTAssertTrue(none.data(kept: noneText.kept, dropped: 0)["firstRef"] is NSNull)
    // Cut to fit: the range is of what's left, and the header says it was cut.
    let cut = snapshot((1...40).map { control(100 + $0, "Button number \($0)") }).text(maxChars: 200)
    XCTAssertGreaterThan(cut.dropped, 0)
    let shown = try XCTUnwrap(DewSnapshot.refRange(cut.kept))
    XCTAssertTrue(cut.text.contains("; \(DewSnapshot.rangeText(shown)) (cut to fit: see the end)\n"), cut.text)
    XCTAssertLessThan(shown.upperBound, 140, "what was cut isn't in the range")
    // A diff names the refs its lines give with what they read as now.
    let before = snapshot([control(52, "Save"), control(53, "Old")])
    let after = snapshot([control(52, "Saved"), control(70, "New")])
    let diffed = after.diffText(against: before, maxChars: 1000)
    XCTAssertTrue(diffed.text.contains("; refs @52-@70 shown\n"), diffed.text)
    XCTAssertEqual(diffed.shown.compactMap(\.ref).sorted(), [52, 70], "not the gone @53")
  }

  func testAnotherDocumentOrNoneGivesTheWholeSnapshot() {
    let now = snapshot([control(21, "Go")], doc: "new")
    let first = now.diffText(against: nil, maxChars: 1000)
    XCTAssertNil(first.diff)
    XCTAssertTrue(first.text.hasPrefix("no earlier snapshot"), first.text)
    XCTAssertTrue(first.text.contains(#"@21 button "Go""#), first.text)
    let navigated = now.diffText(against: snapshot([control(1, "Go")], doc: "old"), maxChars: 1000)
    XCTAssertNil(navigated.diff)
    XCTAssertTrue(navigated.text.hasPrefix("the page navigated"), navigated.text)
  }

  // MARK: Redrawn, scrolled away

  /// Rows of a list the page drew again (new nodes, new refs): each `combobox "Status"` told apart by its row's words.
  func rows(_ firstRef: Int, saveRef: Int) -> [Item] {
    (0..<12).flatMap { [text("Order \($0)"), control(firstRef + $0, "Status", role: "combobox", value: "Open")] }
      + [text("Done with the list"), control(saveRef, "Save")]
  }

  func testARedrawnListIsOneLineWithItsNewRefs() throws {
    let before = snapshot(rows(37, saveRef: 52)), after = snapshot(rows(96, saveRef: 110))
    let diff = DewSnapshot.diff(from: before, to: after)
    XCTAssertEqual(diff.redrawn.compactMap(\.old.ref), Array(37...48) + [52])
    XCTAssertEqual(diff.redrawn.compactMap(\.new.ref), Array(96...107) + [110])
    XCTAssertEqual(DewSnapshot.render(diff), ["= 13 controls redrawn as they were, new refs (the old refs are stale): @37-@48 → @96-@107, @52 → @110"])
    // The data is as it was: each one is still gone by its old ref and added by its new one.
    XCTAssertEqual(diff.added.count, 13)
    XCTAssertEqual(diff.gone.count, 13)
    XCTAssertEqual((DewSnapshot.data(diff)["added"] as? [Any])?.count, 13)
    // The line gives the new refs: they're what the answer hands out.
    let diffed = after.diffText(against: before, maxChars: 1000)
    XCTAssertTrue(diffed.text.contains("; refs @96-@110 shown\n"), diffed.text)
    XCTAssertEqual(diffed.shown.compactMap(\.ref), Array(96...107) + [110])
    // One of them: said as one.
    let one = DewSnapshot.diff(from: snapshot([text("Total"), control(4, "Pay")]), to: snapshot([text("Total"), control(9, "Pay")]))
    XCTAssertEqual(DewSnapshot.render(one), ["= 1 control redrawn as it was, new ref (the old refs are stale): @4 → @9"])
    // Read differently now (a value, a state, a name, or other words before it): not redrawn as it was.
    let edited = DewSnapshot.diff(from: snapshot([text("Total"), control(4, "Pay")]), to: snapshot([text("Total"), control(9, "Pay", states: ["disabled"])]))
    XCTAssertEqual(DewSnapshot.render(edited), [#"+ @9 button "Pay" (disabled)"#, #"- @4 button "Pay" (gone)"#])
    let moved = DewSnapshot.diff(from: snapshot([text("Order 1"), control(4, "Cancel")]), to: snapshot([text("Order 2"), control(9, "Cancel")]))
    XCTAssertTrue(moved.redrawn.isEmpty, "under another row's words it may be another row's")
  }

  /// The safety rule: a control that isn't the only one of its kind (same reading, same words before it) on both sides is
  /// never paired, so the agent is never told a ref is a row it isn't.
  func testTwoOfAKindAreNeverPaired() {
    let twins = DewSnapshot.diff(from: snapshot([text("Orders"), control(1, "Delete"), control(2, "Delete")]),
                                 to: snapshot([text("Orders"), control(5, "Delete"), control(6, "Delete")]))
    XCTAssertTrue(twins.redrawn.isEmpty)
    XCTAssertEqual(DewSnapshot.render(twins), [#"+ @5 button "Delete""#, #"+ @6 button "Delete""#,
                                               #"- @1 button "Delete" (gone)"#, #"- @2 button "Delete" (gone)"#])
    // One went, its twin stayed: the new one could be either, so it isn't paired.
    let kept = DewSnapshot.diff(from: snapshot([text("A"), control(1, "Edit"), control(2, "Edit")]),
                                to: snapshot([text("A"), control(1, "Edit"), control(9, "Edit")]))
    XCTAssertTrue(kept.redrawn.isEmpty)
    XCTAssertEqual(DewSnapshot.render(kept), [#"+ @9 button "Edit""#, #"- @2 button "Edit" (gone)"#])
    // One went, two came (or two went, one came): never paired.
    XCTAssertTrue(DewSnapshot.diff(from: snapshot([text("A"), control(1, "Edit")]),
                                   to: snapshot([text("A"), control(8, "Edit"), control(9, "Edit")])).redrawn.isEmpty)
    XCTAssertTrue(DewSnapshot.diff(from: snapshot([text("A"), control(1, "Edit"), control(2, "Edit")]),
                                   to: snapshot([text("A"), control(9, "Edit")])).redrawn.isEmpty)
    // A twin scrolled away still counts: it's in the old snapshot.
    XCTAssertTrue(DewSnapshot.diff(from: snapshot([text("A"), control(1, "Edit"), control(2, "Edit")]),
                                   to: snapshot([text("A"), control(9, "Edit")], alive: [2])).redrawn.isEmpty)
    // In a redrawn list with two rows alike, those two stay full lines; the rest are paired.
    var before = rows(37, saveRef: 52), after = rows(96, saveRef: 110)
    before[2] = text("Order 0")
    after[2] = text("Order 0")
    let diff = DewSnapshot.diff(from: snapshot(before), to: snapshot(after))
    XCTAssertEqual(Set(diff.redrawn.compactMap(\.old.ref)), Set(Array(39...48) + [52]))
    let lines = DewSnapshot.render(diff)
    XCTAssertEqual(lines.filter { $0.hasPrefix("+ ") }, [#"+ @96 combobox "Status" = "Open""#, #"+ @97 combobox "Status" = "Open""#], "\(lines)")
    XCTAssertEqual(lines.filter { $0.hasPrefix("- ") }, [#"- @37 combobox "Status" (gone)"#, #"- @38 combobox "Status" (gone)"#], "\(lines)")
    XCTAssertTrue(lines.contains("= 11 controls redrawn as they were, new refs (the old refs are stale): @39-@48 → @98-@107, @52 → @110"), "\(lines)")
  }

  func testControlsScrolledAwayAreOneLine() {
    let before = snapshot((12...43).map { control($0, "Row \($0)") } + [control(50, "Top")])
    let after = snapshot([control(50, "Top"), control(60, "Below")], alive: Set(12...43))
    let lines = DewSnapshot.render(DewSnapshot.diff(from: before, to: after))
    XCTAssertEqual(lines, [#"+ @60 button "Below""#, "… 32 controls scrolled out of view or hidden, refs still valid: @12-@43"])
    let gaps = DewSnapshot.diff(from: before, to: snapshot([control(50, "Top")], alive: Set(12...20).union([30, 31, 40])))
    XCTAssertEqual(gaps.notShown.count, 12, "the data still lists each")
    XCTAssertTrue(DewSnapshot.render(gaps).contains("… 12 controls scrolled out of view or hidden, refs still valid: @12-@20, @30-@31, @40"),
                  "\(DewSnapshot.render(gaps))")
  }

  /// What `--json` gives is as it was: the snapshot's keys, and the diff's, with redrawn controls still in added and
  /// gone.
  func testTheJSONIsAsItWas() throws {
    let page = snapshot(rows(96, saveRef: 110))
    let full = page.text(maxChars: 20_000)
    XCTAssertEqual(Set(page.data(kept: full.kept, dropped: full.dropped).keys),
                   ["document", "url", "title", "viewport", "scrollY", "scrollHeight", "all", "lastRef", "firstRef", "items", "leftOut",
                    "moreControls", "untrusted", "cost"])
    let diff = DewSnapshot.diff(from: snapshot(rows(37, saveRef: 52)), to: page)
    let data = DewSnapshot.data(diff)
    XCTAssertEqual(Set(data.keys), ["added", "gone", "notShown", "changed", "appeared", "disappeared"])
    XCTAssertEqual((data["added"] as? [[String: Any]])?.compactMap { $0["ref"] as? Int }, Array(96...107) + [110])
    XCTAssertEqual((data["gone"] as? [[String: Any]])?.compactMap { $0["ref"] as? Int }, Array(37...48) + [52])
    // What a --diff --json answer hands out: the same refs as before, the redrawn ones' new refs among them.
    XCTAssertEqual(Set(DewSnapshot.shownInDiff(diff, lines: .max).compactMap(\.ref)), Set(Array(96...107) + [110]))
  }

  // MARK: Refs

  func testEveryNumberIsGivenOncePerPage() {
    var book = DewRefBook()
    XCTAssertEqual(book.nextStart, 1)
    book.saw(next: 11)
    book.saw(next: 21)
    // A document back from the back-forward cache reports its own, lower count: numbers still go on from 21.
    book.saw(next: 11)
    XCTAssertEqual(book.nextStart, 21)
    XCTAssertTrue(book.issued(20))
    XCTAssertFalse(book.issued(21))
  }

  func verdict(_ ref: Int, _ facts: DewRefCheck.Facts, _ book: DewRefBook = DewRefBook()) -> DewRefCheck.Verdict {
    DewRefCheck.verdict(ref: ref, facts: facts, book: book, tab: "ab12")
  }

  func refused(_ verdict: DewRefCheck.Verdict) -> String? {
    if case .refused(let message) = verdict { return message }
    return nil
  }

  static let stale = "stale ref: @3 is from another document: another page's, or this one's before it navigated"

  func testARefFromAnotherDocumentIsStaleAndSaysWhatThisPageHas() {
    var book = DewRefBook()
    book.saw(next: 10)
    // The new document hasn't numbered anything yet.
    XCTAssertEqual(refused(verdict(3, .init(document: nil), book)), Self.stale + "; this page has no refs yet (run dew snapshot --tab ab12)")
    XCTAssertEqual(refused(verdict(3, .init(document: nil))), "no @3 on this page: this page has no refs yet (run dew snapshot --tab ab12)")
    // It has, but not 3: whatever has that number elsewhere isn't this document's. Its live refs are named, the nearest
    // thing to "use these instead".
    let numbered = DewRefCheck.Facts(document: "b", next: 66, owned: false, live: [[52, 65]])
    XCTAssertEqual(refused(verdict(3, numbered, book)), Self.stale + "; this page's refs now: @52-@65 (run dew snapshot --tab ab12)")
    XCTAssertEqual(refused(verdict(70, numbered, book)), "no @70 on this page: this page's refs now: @52-@65 (run dew snapshot --tab ab12)")
    let spread = DewRefCheck.Facts(document: "b", next: 200, owned: false, live: [[1, 1], [3, 9]] + (0..<6).map { [20 + $0 * 10, 25 + $0 * 10] })
    XCTAssertEqual(refused(verdict(3, spread, book)), Self.stale + "; this page's refs now: @1, @3-@9, @20-@25, @30-@35, @40-@45, @50-@55, … (run dew snapshot --tab ab12)")
    XCTAssertEqual(refused(verdict(3, .init(document: "b", next: 30, owned: false), book)),
                   Self.stale + "; this page has no refs now (run dew snapshot --tab ab12)", "a document whose nodes all went")
  }

  func testTheBackForwardCacheCaseIsStaleNotTheWrongNode() {
    // A gave 1–10, B 11–20; back on A (cached) new nodes got 21… Forward on B, @21 is A's: B doesn't own it.
    var book = DewRefBook()
    book.saw(next: 22)
    let onB = DewRefCheck.Facts(document: "b", next: 21, owned: false, connected: true, visible: true, x: 1, y: 1)
    XCTAssertEqual(refused(verdict(21, onB, book))?.hasPrefix("stale ref: @21 is from another document"), true)
  }

  func testAGoneHiddenOrCoveredNodeIsRefused() {
    let base = DewRefCheck.Facts(document: "a", next: 10, owned: true, connected: true, visible: true, label: #"button "Save""#, x: 40, y: 50)
    var gone = base
    gone.connected = false
    gone.live = [[4, 9]]
    XCTAssertEqual(refused(verdict(3, gone)), #"stale ref: @3 (button "Save") is gone from the page; this page's refs now: @4-@9 (run dew snapshot --tab ab12)"#)
    var hidden = base
    hidden.visible = false
    XCTAssertEqual(refused(verdict(3, hidden)), #"@3 (button "Save") is hidden now, so nothing was sent (run dew snapshot --tab ab12)"#)
    var covered = base
    covered.coveredBy = #"div.backdrop "Cookies" at 40,50"#
    XCTAssertTrue(refused(verdict(3, covered))?.hasPrefix(#"@3 (button "Save") is covered by div.backdrop "Cookies" at 40,50, so nothing was sent"#) == true)
    var through = covered
    through.passesThrough = true
    XCTAssertTrue(refused(verdict(3, through))?.hasPrefix(#"@3 (button "Save") doesn't take clicks itself (pointer-events)"#) == true,
                  "not called covered by what holds it")
    XCTAssertEqual(verdict(3, base), .target(x: 40, y: 50, label: #"button "Save""#))
    var nowhere = base
    nowhere.x = .nan
    XCTAssertNotNil(refused(verdict(3, nowhere)), "a point that isn't one is never clicked")
  }

  func testFactsReadTheLookupsAnswer() {
    let facts = DewRefCheck.Facts(json: ["doc": "a", "next": 4, "owned": true, "connected": true, "visible": true, "label": "link \"B\"",
                                         "x": 10.5, "y": 20, "through": true, "cover": "div", "live": [[1, 3], [7]]])
    XCTAssertEqual(facts, DewRefCheck.Facts(document: "a", next: 4, owned: true, connected: true, visible: true, label: "link \"B\"",
                                            coveredBy: "div", passesThrough: true, x: 10.5, y: 20, live: [[1, 3]]))
    XCTAssertNil(DewRefCheck.Facts(json: ["doc": NSNull()]).document)
  }

  // MARK: Settled

  func testQuietMeansNoRequestsDomStillAndAFrameAfter() {
    let rules = DewSettle.Rules()
    XCTAssertEqual(DewSettle.pending(.init(at: 0.2, lastFrame: 0.1)), [.network], "the wait's start counts as activity")
    XCTAssertEqual(DewSettle.pending(.init(at: 1, lastFrame: 0.9)), [])
    XCTAssertEqual(DewSettle.pending(.init(at: 1, loading: true, lastFrame: 0.9)), [.loading])
    XCTAssertEqual(DewSettle.pending(.init(at: 1, requests: [0.3], lastNetwork: 0.3, lastFrame: 0.9)), [.requests(1)])
    XCTAssertEqual(DewSettle.pending(.init(at: 1, requests: [0.3 - rules.longRequest], lastNetwork: 0.3, lastFrame: 0.9)), [],
                   "a request running for ages is a stream, not waited for")
    XCTAssertEqual(DewSettle.pending(.init(at: 1, lastNetwork: 0.8, lastFrame: 0.95)), [.network], "a request ended moments ago")
    XCTAssertEqual(DewSettle.pending(.init(at: 1, recentMutations: 2, lastMutation: 0.9, lastFrame: 0.95)), [], "a clock ticking is quiet")
    XCTAssertEqual(DewSettle.pending(.init(at: 1, recentMutations: 9, lastMutation: 0.9, lastFrame: 0.95)), [.dom(9)])
    XCTAssertEqual(DewSettle.pending(.init(at: 1, lastShift: 0.9, lastFrame: 0.95)), [.layout])
    XCTAssertEqual(DewSettle.pending(.init(at: 1, recentMutations: 1, lastMutation: 0.9, lastFrame: 0.8)), [.frame], "nothing drawn since the change")
    XCTAssertEqual(DewSettle.pending(.init(at: 1, lastMutation: 0.9, hidden: true)), [], "a hidden page draws nothing, so that isn't waited for")
    XCTAssertEqual(DewSettle.pending(.init(at: 1, lastFrame: 0.9, unresponsive: true)), [.unresponsive], "a page that doesn't answer isn't quiet")
    // An address that was a file: there's no page to draw.
    XCTAssertEqual(DewSettle.pending(.init(at: 1, lastNetwork: 0.2, downloadAt: 0.3)), [], "nothing more comes")
    XCTAssertEqual(DewSettle.pending(.init(at: 1, requests: [0.2], lastNetwork: 0.2, downloadAt: 0.3)), [.requests(1)], "the page's own request is waited for")
    XCTAssertEqual(DewSettle.pending(.init(at: 1, loading: true, downloadAt: 0.3)), [.loading], "a page still coming is waited for")
  }

  func testATimeoutCoversTheWholeCommandOnce() {
    let began = Date(timeIntervalSinceReferenceDate: 1000)
    // A click with --wait whose load took 5 s, then the watch: a 10 s --timeout leaves 5 s, counted once.
    let watch = began.addingTimeInterval(5)
    XCTAssertEqual(DewSettle.deadline(timeout: 10, commandBegan: began, watchBegan: watch, limit: 10), began.addingTimeInterval(10))
    // No --timeout: the default limit, from when the watch began.
    XCTAssertEqual(DewSettle.deadline(timeout: nil, commandBegan: began, watchBegan: watch, limit: 10), watch.addingTimeInterval(10))
  }

  func testRequestsFromNetworkEvents() {
    var requests = DewSettle.Requests()
    requests.event("Network.requestWillBeSent", ["requestId": "1", "request": ["url": "https://x/api"], "type": "Fetch"], at: 0.2)
    requests.event("Network.requestWillBeSent", ["requestId": "1", "request": ["url": "https://x/api2"], "type": "Fetch"], at: 0.3)
    requests.event("Network.requestWillBeSent", ["requestId": "2", "request": ["url": "data:image/png;base64,AA"]], at: 0.3)
    requests.event("Network.requestWillBeSent", ["requestId": "3", "request": ["url": "https://x/feed"], "type": "EventSource"], at: 0.3)
    XCTAssertEqual(requests.running, ["1": 0.2], "a redirect is the same request; data: and streams aren't counted")
    XCTAssertEqual(requests.seen, 1)
    XCTAssertEqual(requests.lastActivity, 0.3)
    requests.event("Network.loadingFinished", ["requestId": "9"], at: 0.5)
    XCTAssertEqual(requests.lastActivity, 0.3, "one it never saw begin changes nothing")
    requests.event("Network.loadingFailed", ["requestId": "1"], at: 0.6)
    XCTAssertTrue(requests.running.isEmpty)
    XCTAssertEqual(requests.lastActivity, 0.6)
    requests.activity(at: 0.4)
    XCTAssertEqual(requests.lastActivity, 0.6, "never goes back")
    requests.event("Network.requestWillBeSent", ["requestId": "4", "request": ["url": "https://x/poll"]], at: 1)
    XCTAssertEqual(requests.longRunning(at: 7), 1)
  }

  /// A file that comes down takes its own request with it, never the page's: an Export button that also reloads the list.
  func testADownloadsOwnRequestIsntThePages() {
    var requests = DewSettle.Requests()
    func sent(_ id: String, _ url: String, _ type: String, _ at: TimeInterval) {
      requests.event("Network.requestWillBeSent", ["requestId": id, "request": ["url": url], "type": type], at: at)
    }
    sent("list", "https://x/list", "Fetch", 0.1)
    sent("file", "https://x/export", "Other", 0.2)
    sent("file", "https://files.x/report.csv", "Other", 0.25)
    sent("later", "https://x/more", "Fetch", 0.4)
    XCTAssertEqual(requests.running(besides: []).sorted(), [0.1, 0.2, 0.4])
    XCTAssertEqual(requests.running(besides: [(at: 0.3, address: "https://files.x/report.csv#top")]).sorted(), [0.1, 0.4], "where it went on to")
    XCTAssertEqual(requests.running(besides: [(at: 0.3, address: "https://x/export")]).sorted(), [0.1, 0.2, 0.4], "another address")
    XCTAssertEqual(requests.running(besides: [(at: 0.3, address: nil)]).sorted(), [0.1, 0.2, 0.4])
    requests.event("Network.loadingFailed", ["requestId": "file"], at: 0.5)
    // The address opened that was a file, and one opened since.
    sent("page", "https://x/a.csv", "Document", 0.6)
    XCTAssertEqual(requests.running(besides: [(at: 0.7, address: nil)]).sorted(), [0.1, 0.4], "a document that turned out to be a file")
    XCTAssertEqual(requests.running(besides: [(at: 0.5, address: nil)]).sorted(), [0.1, 0.4, 0.6], "a document asked for since is the page's")
  }

  func testReportSaysWhatItWaitedFor() {
    let settled = DewSettle.Report(settled: true, waited: 1.42, requests: 2, mutations: 14)
    XCTAssertEqual(settled.text, "settled after 1.4 s: 2 requests, 14 DOM changes, then quiet, and a frame drawn")
    XCTAssertEqual(settled.data["ms"] as? Int, 1420)
    let not = DewSettle.Report(settled: false, waited: 10, pending: [.requests(1), .dom(30)])
    XCTAssertEqual(not.text, "the page hadn't settled after 10.0 s: 1 request still running, the page still changing (30 DOM changes in the last 500 ms)")
    XCTAssertFalse(DewSettle.Report(settled: true, waited: 0.6, downloaded: true).text.contains("frame"), "a file came instead: no frame to claim")
    var rules = DewSettle.Rules()
    rules.domWindow = 0.25
    XCTAssertTrue(DewSettle.Report(settled: false, waited: 1, pending: [.dom(5)], rules: rules).text.contains("last 250 ms"), "says the rules in effect")
    XCTAssertNil(settled.data["unseen"], "a Chromium page's report is as it was")
    // A WebKit page: no Network events or layout shifts, said in the text and the data, and no "nothing happened".
    let webKit = DewSettle.Report(settled: true, waited: 0.62, engine: .webkit)
    XCTAssertEqual(webKit.text, "settled after 0.6 s: no DOM changes, and a frame drawn; on a WebKit page, requests still running and layout shifts aren't seen")
    XCTAssertEqual(webKit.data["unseen"] as? [String], ["requests still running", "layout shifts"])
    XCTAssertTrue(DewSettle.Report(settled: false, waited: 10, pending: [.dom(9)], engine: .webkit).text.hasSuffix("on a WebKit page, requests still running and layout shifts aren't seen"),
                  "and when it hadn't settled")
  }

  func testSnapshotAndSettledOptions() throws {
    let args = try DewArguments(parsing: ["--diff", "--max-chars", "500", "--settled", "--all", "--part", "@7"])
    XCTAssertEqual(args[option: "part"], "@7")
    XCTAssertTrue(args.has("diff") && args.has("settled") && args.has("all"))
    XCTAssertEqual(args[option: "max-chars"], "500")
  }

  /// A click's handler changes the page as the click lands, before the wait's first look: counted from the total when
  /// the watch began, those changes are the click's (a cart badge going to 1), not "nothing happened".
  func testSettleCountsTheChangesTheInputMade() {
    var count = DewSettle.MutationCount(atBegin: 10)
    XCTAssertEqual(count.count(total: 13), 3, "the click's own three changes, there at the first look")
    XCTAssertEqual(count.count(total: 15), 5)
    XCTAssertEqual(count.count(total: 2), 2, "a new document counts again from 0")
    var unknown = DewSettle.MutationCount(atBegin: nil)
    XCTAssertEqual(unknown.count(total: 13), 0, "no total from the start: counted from the first look")
    XCTAssertEqual(unknown.count(total: 14), 1)
    XCTAssertEqual(DewSettle.Report(settled: true, waited: 0.6, mutations: 3).text,
                   "settled after 0.6 s: 3 DOM changes, then quiet, and a frame drawn")
  }

  /// A quiet, responsive page that never draws a frame (e.g. a background tab woken for timers) settles after
  /// `frameTimeout` instead of waiting out the full 10 s limit, while a loading, busy, or changing page still waits.
  func testQuietPageWithoutFrameSettlesAfterFrameTimeout() {
    let rules = DewSettle.Rules()
    XCTAssertEqual(DewSettle.pending(.init(at: 0.8, lastFrame: nil), rules: rules), [.frame], "still waits before frameTimeout")
    XCTAssertEqual(DewSettle.pending(.init(at: 1.0, lastFrame: nil), rules: rules), [], "settles once quiet for frameTimeout")
    XCTAssertEqual(DewSettle.pending(.init(at: 1.5, lastMutation: 0.9, lastFrame: 0.8), rules: rules), [.frame], "counted from quietSince, not 0")
    XCTAssertEqual(DewSettle.pending(.init(at: 2.0, lastMutation: 0.9, lastFrame: 0.8), rules: rules), [], "settled once past frameTimeout after lastMutation")
    XCTAssertEqual(DewSettle.pending(.init(at: 5.0, loading: true, lastFrame: nil), rules: rules), [.loading, .frame], "still loading never settles early")
    XCTAssertEqual(DewSettle.pending(.init(at: 5.0, lastFrame: nil, unresponsive: true), rules: rules), [.unresponsive, .frame], "busy main thread never settles early")
    XCTAssertEqual(DewSettle.pending(.init(at: 5.0, recentMutations: 5, lastMutation: 4.9, lastFrame: nil), rules: rules), [.dom(5), .frame], "mutating DOM never settles early")
    XCTAssertEqual(DewSettle.Report(settled: true, waited: 1.0, frameDrawn: false).text,
                   "settled after 1.0 s: nothing happened (no frame drawn)")
  }
}
