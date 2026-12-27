import XCTest
@testable import DewCore

/// The snapshot's short text: rows of one shape under one head, menus on a line, a list that goes on past the page. What
/// it leaves out of a line can always be read back (`DewSnapshotText`) or asked for by the command it names.
final class DewSnapshotRowsTests: XCTestCase {
  typealias Item = DewSnapshot.Item

  func snapshot(_ items: [Item], groups: [DewSnapshot.RowGroup] = [], all: Bool = true) -> DewSnapshot {
    var page = DewSnapshot(document: "d", url: "https://shop.example/", title: "Shop", viewport: [800, 600], all: all, items: items, firstRef: 1, nextRef: 900)
    page.groups = groups
    return page
  }

  func link(_ ref: Int, _ name: String, _ url: String, depth: Int = 1) -> Item {
    Item(kind: .control, depth: depth, ref: ref, role: "link", name: name, url: url)
  }

  func button(_ ref: Int, _ name: String, depth: Int = 1, states: [String] = []) -> Item {
    Item(kind: .control, depth: depth, ref: ref, role: "button", name: name, states: states)
  }

  func text(_ words: String, depth: Int = 1) -> Item { Item(kind: .text, depth: depth, name: words) }

  /// `rows`, each a list of a cell's items (none: an empty cell), as the page script places them.
  func placed(_ rows: [[Item?]], group: Int = 0) -> [Item] {
    rows.enumerated().flatMap { row, cells in
      cells.enumerated().compactMap { column, item in
        item.map { item in
          var item = item
          item.places = [.init(group: group, row: row, column: column)]
          return item
        }
      }
    }
  }

  func body(_ text: String) -> [String] {
    let lines = text.components(separatedBy: "\n")
    return Array(lines[((lines.firstIndex(of: "") ?? -1) + 1)...])
  }

  let shop: [(name: String, price: String)] = [("Oak lamp", "$20.00"), ("Pine lamp", "$31.50"), ("Brass lamp", "$8.25"), ("Glass lamp", "$90.00")]

  /// Cards of a shop: a picture's link, the name's link (the same address), a price, perhaps a note, a button.
  func cards() -> [Item] {
    [Item(kind: .landmark, role: "main")] + placed(shop.enumerated().map { i, thing in
      let address = "/p/\(thing.name.lowercased().replacingOccurrences(of: " ", with: "-"))-\(4_100 + i * 37)?ref=list"
      return [link(10 + i * 3, thing.name, address), link(11 + i * 3, thing.name, address), text(thing.price), i == 2 ? text("Last one") : nil,
              button(12 + i * 3, "Add to basket")]
    })
  }

  func testRowsOfOneShapeAreALineEachUnderOneHead() {
    let page = snapshot(cards(), groups: [.init()])
    let said = page.text(maxChars: 100_000).text
    XCTAssertEqual(said.components(separatedBy: "Add to basket").count, 2, "what every row has is said once: \(said)")
    XCTAssertEqual(said.components(separatedBy: "Brass lamp").count, 2, "and a row's own words once: \(said)")
    let rows = body(said).filter { $0.hasPrefix("@") }
    XCTAssertEqual(rows.count, 4, said)
    XCTAssertTrue(rows[2].contains(" | $8.25 | Last one | @18"), "each cell in its place: \(rows[2])")
    XCTAssertTrue(rows[3].contains(" | $90.00 |  | @21"), "an empty one shows: \(rows[3])")
  }

  func choice(_ ref: Int, _ options: [String]) -> Item {
    var item = Item(kind: .control, depth: 1, ref: ref, role: "combobox", name: "Size \(ref)", value: options[0])
    item.options = options.map { .init($0) }
    return item
  }

  /// Every ref, name and address comes back from the text exactly, whatever the head took out of the rows.
  func testEveryControlReadsBackFromTheText() {
    let nasty = ["a | b", "@9 button", "ends (disabled)", "goes → /evil", "is = \"x\"", "\"quoted\"", "{2} * {}", " spaced "]
    let cases: [(what: String, items: [Item], groups: [DewSnapshot.RowGroup])] = [
      ("cards", cards(), [.init()]),
      ("a table: a name inside another's, ids in addresses",
       placed((0..<6).map { i in [button(100 + i * 3, "Select SH-40\(i)7"), link(101 + i * 3, "SH-40\(i)7", "/shipments/SH-40\(i)7"), text("Rotterdam \(i)"),
                                  button(102 + i * 3, "Actions for SH-40\(i)7")] }), [.init(headings: [1: "Shipment", 2: "From"])]),
      ("one row's name isn't like the others'",
       placed((0..<6).map { i in [button(200 + i * 2, i == 4 ? "Sold out" : "Buy", states: i == 4 ? ["disabled"] : []), link(201 + i * 2, "Thing \(i)", "/t?id=\(i * 7)")] }), [.init()]),
      ("words that look like the text around them",
       placed(nasty.enumerated().map { i, words in [link(300 + i * 2, words, "/x/\(i)#a"), text(words), button(301 + i * 2, words)] }), [.init()]),
      ("one thing a row", placed((0..<7).map { i in [link(400 + i, "Tag \(i) (\(i * 3))", "#tag\(i)")] }), [.init()]),
      ("rows, then a button that isn't one of them", placed((0..<5).map { i in [link(500 + i, "Page \(i)", "/\(i)", depth: 0)] }) + [button(520, "Go", depth: 0)], [.init()]),
      ("a first cell of words the head has a part of",
       placed((0..<6).map { i in [text("Garden tool \(i)"), link(700 + i, "Garden tool \(i)", "/tools/garden-tool-\(i)")] }), [.init()]),
      ("a list's options, then a link on its line", {
        var list = Item(kind: .control, depth: 1, ref: 800, role: "combobox", name: "Show", value: "Any")
        list.options = [.init("Any"), .init("Paid", disabled: true), .init("@9 button")]
        list.moreOptions = 3
        var sort = link(801, "Sort by paid", "/?sort=paid")
        sort.glued = true
        return [list, sort]
      }(), []),
      ("choices before a link, the same ones in each row and each row's own",
       placed((0..<6).map { i in [choice(800 + i * 4, ["Small", "Large"]), choice(801 + i * 4, ["Red \(i)", "Blue"]), link(802 + i * 4, "Shirt \(i)", "/shirts/\(i)"), button(803 + i * 4, "Buy")] }), [.init()]),
      ("a choice and a link in one place", placed((0..<6).map { i in [text("Row \(i)"), i % 2 == 0 ? link(900 + i, "Why \(i)", "/why/\(i)") : choice(900 + i, ["Yes", "No"]), button(920 + i, "Save this answer"), link(940 + i, "Why we ask this", "/help/questions/why/\(i)")] }).flatMap { item -> [Item] in
        guard item.options != nil, let ref = item.ref else { return [item] }
        var more = link(ref + 50, "More \(ref)", "/more/\(ref)")
        more.places = item.places
        return [item, more]
      }, [.init()]),
      ("addresses cut short", placed((0..<5).map { i in [link(600 + i, "Long \(i)", "/long/\(i)/aaaaaaaaaaaa…")] }), [.init()]),
    ]
    for (what, items, groups) in cases {
      let page = snapshot(items, groups: groups)
      let said = page.text(maxChars: 100_000).text
      let want = items.filter { $0.kind == .control }.map { DewSnapshotText.Control(ref: $0.ref, name: $0.name, address: $0.url) }
      XCTAssertEqual(DewSnapshotText.controls(in: body(said).joined(separator: "\n")), want, "\(what):\n\(said)")
    }
  }

  /// Links among a paragraph's words sit in like places too, but a table of them would tear the sentences apart.
  func testProseStaysInReadingOrder() {
    let items = (0..<6).flatMap { i -> [Item] in
      var cells = [text("Set the first value of step \(i) in"), link(10 + i * 2, "settings", "/s\(i)"), text("and then the second in"), link(11 + i * 2, "profiles", "/p\(i)")]
      for (index, column) in [0, 1, 0, 1].enumerated() { cells[index].places = [.init(group: 0, row: i, column: column)]; cells[index].glued = index > 0 }
      return cells
    }
    let said = snapshot(items, groups: [.init()]).text(maxChars: 100_000).text
    XCTAssertTrue(said.contains(#""Set the first value of step 3 in" @16 link "settings" → /s3 "and then the second in" @17 link "profiles" → /p3"#), said)
  }

  func testAColumnWithNothingInItKeepsItsHeading() {
    let items = placed((0..<5).map { i in [link(10 + i, "Order number \(i)", "/orders/\(i)"), text("Open \(i)"), nil] })
    let said = snapshot(items, groups: [.init(headings: [0: "Order", 1: "State", 2: "Tags"])]).text(maxChars: 100_000).text
    XCTAssertTrue(said.contains(#"nothing under "Tags""#), said)
  }

  /// What a table's cell holds has its own column only where every row has the same there; a row with less keeps what it
  /// has together, so nothing slides under another's place.
  func testAMissingItemNeverShiftsItsRow() {
    let plans = [["$11", "$12", "$13"], ["$21", "$22", "$23"], ["$31", "$33"], ["$41", "$42", "$43"], ["$51", "$52", "$53"]]
    let items = plans.enumerated().flatMap { row, prices in
      ([text("Plan number \(row)")] + prices.map { text($0) } + [button(10 + row, "Choose this plan now")]).enumerated().map { nth, item in
        var item = item
        item.places = [.init(group: 0, row: row, column: nth == 0 ? 0 : nth <= prices.count ? 1 : 2)]
        return item
      }
    }
    let said = snapshot(items, groups: [.init()]).text(maxChars: 100_000).text
    XCTAssertTrue(said.contains(#" | "$31" "$33" | @12"#), "one cell, its own words: \(said)")
    XCTAssertFalse(said.contains("$31 | $33"), "never a column each: \(said)")
  }

  /// One cell of a table is words in one row and a link in another: still one column, under one heading. A heading over
  /// something in every row isn't said to have nothing under it.
  func testATablesCellIsOneColumnWhateverItHolds() {
    let items = (0..<6).flatMap { row -> [Item] in
      var cells = [link(10 + row * 2, "Order number \(row)", "/orders/\(row)"), row % 2 == 0 ? text("Kim \(row)") : link(40 + row, "Kim \(row)", "/people/\(row)"),
                   button(11 + row * 2, "Refund this order")]
      for (index, column) in [3, row % 2 == 0 ? 0 : 4, 5].enumerated() { cells[index].places = [.init(group: 0, row: row, column: column)] }
      return cells
    }
    let group = DewSnapshot.RowGroup(headings: [0: "Ref", 1: "Owner", 2: "Do", 3: "Tags"], cells: [3: 0, 0: 1, 4: 1, 5: 2])
    let said = snapshot(items, groups: [group]).text(maxChars: 100_000).text
    XCTAssertEqual(said.components(separatedBy: "\"Owner\"").count, 2, said)
    XCTAssertTrue(said.contains(#"; nothing under "Tags""#) && !said.contains(#"nothing under "Ref""#), said)
    XCTAssertTrue(said.contains(#"| "Kim 2" |"#) && said.contains(#"| @43 link "Kim 3" → /people/3 |"#), said)
  }

  /// Rows said as lines, not a table: a line for each at least, never two rows' words on one.
  func testRowsWhoseWordsArentListedSaySo() {
    // The page has more words than are listed: from there on, a blank cell isn't an empty one.
    let rows: [[Item?]] = (0..<8).map { [link($0 + 1, "Order number \($0)", "/order/\($0)"), $0 < 4 ? text("\($0) EUR") : nil] }
    let group = DewSnapshot.RowGroup(headings: [0: "Order", 1: "Amount", 2: "Owner"], lostFrom: 4)
    let said = snapshot(placed(rows), groups: [group]).text(maxChars: 40_000).text
    XCTAssertTrue(said.contains(#"| "Amount"; words from row 5 on aren't listed"#), said)
    XCTAssertFalse(said.contains("nothing under"), said)
  }

  func testRowsThatStayLinesDontRunTogether() {
    var items = ["Region 0", "Seller 0a", "10 EUR", "Seller 0b", "20 EUR"].map { text($0) }
    items[3].startsRow = true
    XCTAssertEqual(body(snapshot(items).text(maxChars: 100_000).text), [#"  "Region 0" "Seller 0a" "10 EUR""#, #"  "Seller 0b" "20 EUR""#])
  }

  // MARK: Menus

  func menuPage(links: Int = 20) -> [Item] {
    [Item(kind: .landmark, role: "navigation", name: "Shop")] + (1...links).map { link($0, "Department \($0)", "/departments/\($0)") }
      + [button(50, "Close the menu"), Item(kind: .landmark, role: "main")] + (0..<6).map { text("A paragraph of the page's own words, number \($0), long enough to stay a line.") }
  }

  func testALongMenuIsALineThatSaysHowToReadIt() throws {
    let page = snapshot(menuPage())
    let said = page.text(maxChars: 100_000)
    let line = try XCTUnwrap(body(said.text).first)
    XCTAssertTrue(line.hasPrefix(#"navigation "Shop": 20 links folded, @1-@20, "#), line)
    XCTAssertTrue(line.hasSuffix(": dew snapshot --part @1"), line)
    XCTAssertTrue(said.text.contains(#"@50 button "Close the menu""#), "its buttons stay")
    XCTAssertFalse(said.text.contains("Department 19"))
    XCTAssertEqual(said.kept.count, page.items.count, "the data still has them all")

    let part = try XCTUnwrap(page.part(holding: 1)).text(maxChars: 100_000).text
    XCTAssertTrue((1...20).allSatisfy { part.contains("Department \($0)") }, part)
    XCTAssertTrue(part.contains(#"one part of the page, navigation "Shop""#), part)
    XCTAssertFalse(part.contains("paragraph"), "and nothing else")
    XCTAssertNil(page.part(holding: 77), "no such ref")

    XCTAssertTrue(page.text(maxChars: 100_000, folding: .nothing).text.contains("Department 19"), "--full")
    XCTAssertTrue(snapshot(menuPage(), all: false).text(maxChars: 100_000).text.contains("Department 19"), "what's on screen isn't folded")
    XCTAssertTrue(snapshot(menuPage(links: 12)).text(maxChars: 100_000).text.contains("Department 11"), "nor a short menu")
    XCTAssertTrue(snapshot(Array(menuPage().prefix(24))).text(maxChars: 100_000).text.contains("Department 19"), "nor a page with little else")
  }

  /// What says something now stays when a menu is folded: an alert, a dialog and what's in it, a frame, a link that's
  /// open or picked. The other words are counted.
  func testAFoldedMenuKeepsWhatSaysSomethingNow() {
    var page = menuPage()
    let end = page.firstIndex { $0.ref == 20 }! + 1
    var alert = text("Your account is suspended", depth: 2), renew = link(60, "Renew now", "/renew", depth: 2)
    alert.notice = true
    renew.held = true
    page.insert(contentsOf: [
      text("Phone: 555-0199", depth: 2), text("Open 9 to 5", depth: 2), alert, renew,
      Item(kind: .control, depth: 2, ref: 61, role: "link", name: "Inbox", states: ["expanded"], url: "/inbox"),
      Item(kind: .landmark, depth: 2, role: "dialog", name: "Storage full"), text("Mail is no longer coming in", depth: 3), link(62, "Buy more", "/buy", depth: 3),
      Item(kind: .frame, depth: 2, url: "/join", seenInto: true), button(63, "Join", depth: 3),
    ], at: end)
    let said = snapshot(page).text(maxChars: 100_000).text
    XCTAssertTrue(said.contains("20 links and 2 texts folded, @1-@20,"), said)
    for kept in ["Your account is suspended", #"@60 link "Renew now""#, #"@61 link "Inbox""#, #"dialog "Storage full""#, "Mail is no longer coming in", #"@62 link "Buy more""#, "/join", #"@63 button "Join""#] {
      XCTAssertTrue(said.contains(kept), "\(kept): \(said)")
    }
    XCTAssertFalse(said.contains("555-0199"))
  }

  /// Too much for the room: whole rows go, and the head says how many are left.
  func testRowsThatDontFitAreCounted() throws {
    let items = placed((0..<40).map { i in [link(100 + i * 2, "Thing number \(i)", "/things/\(i)"), text("Row \(i)'s own words"), button(101 + i * 2, "Buy")] })
    let page = snapshot(items, groups: [.init()])
    let cut = page.text(maxChars: 900)
    let rows = body(cut.text).prefix { !$0.isEmpty }.filter { $0.hasPrefix("@") }
    XCTAssertTrue((5..<40).contains(rows.count), cut.text)
    XCTAssertTrue(cut.text.contains("\(rows.count) of 40 rows (the others didn't fit): "), cut.text)
    XCTAssertEqual(cut.dropped, 40 - rows.count)
    XCTAssertEqual(DewSnapshotText.addresses(in: cut.text), (0..<rows.count).map { "/things/\($0)" })
    // The page says how many there are in all, too.
    let part = snapshot(items, groups: [.init(total: 840)]).text(maxChars: 900).text
    XCTAssertTrue(part.contains(" of 40 rows here of 840 (the others didn't fit): "), part)
    XCTAssertEqual(DewSnapshotText.addresses(in: part).first, "/things/0", part)
    XCTAssertFalse(DewSnapshotText.addresses(in: part).contains { !$0.hasPrefix("/things/") }, part)
  }

  /// Rows alike only in their boxes (a label, then a field, a list or a button) are lines, not a table of empty cells.
  func testAFormOfDifferentFieldsStaysLines() {
    func field(_ ref: Int, _ name: String, role: String) -> Item { Item(kind: .control, depth: 1, ref: ref, role: role, name: name, value: "", states: ["required"]) }
    let page = snapshot(placed([
      [text("First name *"), nil, nil, nil, field(1, "First name *", role: "textbox")],
      [text("Last name *"), nil, nil, nil, field(2, "Last name *", role: "textbox")],
      [text("Email *"), nil, nil, nil, field(3, "Email *", role: "textbox")],
      [text("Type of service *"), nil, nil, field(4, "Type of service *", role: "combobox")],
      [text("Preferred time"), nil, field(5, "Preferred time", role: "button")],
      [text("Details"), field(6, "Details", role: "searchbox")],
    ]), groups: [.init()])
    let said = page.text(maxChars: 10_000).text
    XCTAssertTrue(said.contains(#"@4 combobox "Type of service *" = "" (required)"#), said)
    XCTAssertFalse(said.contains("rows:"), said)
  }

  /// Words cut short say so where they are, by how much and what has the rest: on a line, in a cell, in what every row has.
  func testWordsCutShortSaySoWhereTheyAre() {
    func cut(_ item: Item, _ count: Int = 1_240) -> Item { var item = item; item.clipped = count; return item }
    let mark = " (+1240 characters: --full)"
    var field = Item(kind: .control, depth: 1, ref: 3, role: "textbox", name: "Note", value: "A first…", states: ["required"])
    field.valueClipped = 90
    let long = text("The first words of a long paragraph…")
    var page = snapshot([cut(long), cut(Item(kind: .heading, depth: 1, name: "A long heading…", level: 2)), cut(link(1, "A long card…", "/card")), button(2, "Go"), field])
    let said = page.text(maxChars: 1_000).text
    for line in [#""The first words of a long paragraph…""# + mark, #"h2 "A long heading…""# + mark, #"@1 link "A long card…""# + mark + " → /card",
                 #"@3 textbox "Note" = "A first…" (+90 characters: --full) (required)"#] {
      XCTAssertTrue(said.contains(line), "\(line) in \(said)")
    }
    XCTAssertEqual(DewSnapshotText.controls(in: said).prefix(1), [.init(ref: 1, name: "A long card…", address: "/card")])
    XCTAssertTrue(said.contains("4 are cut short, 3810 characters in all, each marked (+n characters: --full): dew snapshot --full has every word"), said)
    XCTAssertEqual(DewSnapshot.data(cut(long))["cut"] as? Int, 1_240)
    XCTAssertEqual(DewSnapshot.data(field)["valueCut"] as? Int, 90)

    // In rows: a cell's words, a control's, and ones every row has alike.
    let rows = placed((0..<6).map { i in
      [i == 2 ? cut(link(10 + i, "Card \(i) goes on…", "/c/\(i)")) : link(10 + i, "Card \(i)", "/c/\(i)"), i == 4 ? cut(text("Row \(i) goes on…")) : text("Row \(i), whole"),
       cut(text("The same start of a rule…"))]
    })
    let table = snapshot(rows, groups: [.init()]).text(maxChars: 10_000).text
    XCTAssertTrue(table.contains("6 rows: "), table)
    XCTAssertEqual(table.components(separatedBy: mark).count - 1, 8, table)
    XCTAssertEqual(DewSnapshotText.controls(in: table).map(\.name), (0..<6).map { $0 == 2 ? "Card 2 goes on…" : "Card \($0)" }, table)

    // The page's own words can't pass for the mark.
    let own = "Card (+9 characters: --full)"
    let posing = snapshot(placed((0..<6).map { i in [link(10 + i, i == 1 ? own : "Card \(i)", "/c/\(i)"), text("Row \(i)")] }), groups: [.init()]).text(maxChars: 10_000).text
    XCTAssertEqual(DewSnapshotText.controls(in: posing).map(\.name)[1], own, posing)

    page.textsLost = 12
    XCTAssertTrue(page.text(maxChars: 1_000).text.contains("12 more texts aren't listed: dew text has all the words"))
    page.closedBoxes = 1
    XCTAssertTrue(page.text(maxChars: 1_000).text.contains("1 closed box isn't read (a browser extension's, or one the page doesn't show to be its own): dew screenshot shows it"))
    XCTAssertEqual(page.data(kept: [], dropped: 0)["closedBoxes"] as? Int, 1)
  }

  // MARK: Lists that go on

  func testAListThatGoesOnSaysSo() {
    func list(_ rows: Int, before: [Item] = [], after: [Item] = [], total: Int = 0) -> String? {
      let items = before + placed((0..<rows).map { i in [link(100 + i, "Thing number \(i)", "/things/\(i)"), text("\(i) left")] }) + after
      return snapshot(items, groups: [.init(total: total), .init()]).goesOn
    }
    var marked = link(9, "2", "/?page=2")
    marked.leadsOn = true
    let next = link(9, "Next", "/?page=2"), pages = [link(7, "1", "/?page=1"), link(8, "2", "/?page=2")]
    let goesOn: [(what: String, said: String?, has: [String])] = [
      ("a range and Next", list(12, before: [text("1–12 of 1,214 results")], after: [next]), ["12 rows here", #""1–12 of 1,214 results""#, #"next: @9 link "Next" → /?page=2"#]),
      ("pages and a word for next", list(12, before: [text("Page 1 of 9")], after: [link(9, "Older", "/?page=2")]), ["isn't all", "@9"]),
      ("another language", list(12, before: [text("1-12 von 340")], after: [link(9, "Nächste Seite", "/?s=2")]), ["1-12 von 340", "@9"]),
      ("the page marks what's next", list(12, after: [marked]), ["isn't all", #"@9 link "2""#]),
      ("Next among page numbers", list(12, after: pages + [next]), ["@9"]),
      ("a button right after rows", list(12, after: [button(9, "Show more papers")]), [#"@9 button "Show more papers""#]),
      ("a menu longer than the list", list(12, before: [Item(kind: .landmark, depth: 0, role: "navigation")]
        + placed((0..<30).map { i in [link(i, "Place \(i)", "/\(i)")] }, group: 1) + [Item(kind: .landmark, depth: 0, role: "main"), text("1–12 of 480")], after: [next]), ["12 rows here"]),
      ("the table's own count", list(12, total: 840), ["840 in all", "no control here"]),
      ("a count, and nothing sure", list(12, before: [text("60 messages")]), ["may not be all", #""60 messages""#]),
    ]
    for (what, said, has) in goesOn { for part in has { XCTAssertTrue(said?.contains(part) ?? false, "\(what): \(part) in \(said ?? "nothing")") } }
    var buy = link(9, "Buy now with one press", "/buy")
    buy.leadsOn = true
    let silent: [(what: String, said: String?)] = [
      ("what the page marks as next, whose name isn't a way on", list(12, after: [buy])),
      ("nothing says so", list(12)), ("the last page", list(12, before: [text("Page 9 of 9")], after: [link(9, "First", "/")])),
      ("all of it", list(12, before: [text("12 results")])), ("the last rows", list(4, before: [text("1,211–1,214 of 1,214")])),
      ("a calendar's or a wizard's Next", list(12, before: [button(5, "Next month")], after: [button(6, "Next step"), button(7, "Next")])),
      ("Next that can't be pressed", list(12, after: pages + [button(9, "Next", states: ["disabled"])])),
      ("a rating", list(12, before: [text("4.1 out of 5"), text("Step 1 of 4"), text("10-12/2025")])),
    ]
    for (what, said) in silent { XCTAssertNil(said, what) }
  }
}
