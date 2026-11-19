import XCTest
@testable import DewCore

/// Export bookmarks (`ShelfExport`): the Netscape bookmarks file, Unsorted and each shelf as folders with their trees
/// in order, the Bar shelf as the toolbar folder, escaping, dates, the command, and 20,000 pages.
@MainActor
final class ShelfExportTests: XCTestCase {
  private let t0 = Date(timeIntervalSince1970: 1_790_000_000)

  private func url(_ s: String) -> URL { URL(string: s)! }

  private static let header = """
  <!DOCTYPE NETSCAPE-Bookmark-file-1>
  <!-- This is an automatically generated file.
       It will be read and overwritten.
       DO NOT EDIT! -->
  <META HTTP-EQUIV="Content-Type" CONTENT="text/html; charset=UTF-8">
  <TITLE>Bookmarks</TITLE>
  <H1>Bookmarks</H1>
  <DL><p>

  """

  /// Unsorted with one page, a "Bar" shelf, and "Docs": a folder with a page, an empty folder, then a loose page.
  private func sampleLibrary() throws -> BrowserLibrary {
    let library = BrowserLibrary()
    library.saveToUnsorted(url: url("https://a.com"), title: "A", at: t0 + 10)
    let bar = library.addShelf(title: "Bar", icon: "⭐️", at: t0)
    library.placePage(url: url("https://b.com"), title: "B", in: bar.id, at: t0 + 1)
    let docs = library.addShelf(title: "Docs", icon: "📘", at: t0 + 2)
    let api = try XCTUnwrap(library.addShelfFolder(title: "API", in: docs.id, at: t0 + 3))
    library.placePage(url: url("https://auth.com"), title: "Auth", in: api.id, at: t0 + 4)
    XCTAssertNotNil(library.addShelfFolder(title: "Empty", in: docs.id, at: t0 + 5))
    library.placePage(url: url("https://loose.com"), title: "Loose", in: docs.id, at: t0 + 6)
    return library
  }

  func testTheFileHasUnsortedThenEachShelfWithItsTreeInOrder() throws {
    let library = try sampleLibrary()
    let file = ShelfExport.html(library.shelfTree)
    XCTAssertEqual(file.pages, 4)
    XCTAssertEqual(file.html, Self.header + """
        <DT><H3 ADD_DATE="1790000010">Unsorted</H3>
        <DL><p>
            <DT><A HREF="https://a.com" ADD_DATE="1790000010">A</A>
        </DL><p>
        <DT><H3 ADD_DATE="1790000000" PERSONAL_TOOLBAR_FOLDER="true">Bar</H3>
        <DL><p>
            <DT><A HREF="https://b.com" ADD_DATE="1790000001">B</A>
        </DL><p>
        <DT><H3 ADD_DATE="1790000002">Docs</H3>
        <DL><p>
            <DT><H3 ADD_DATE="1790000003">API</H3>
            <DL><p>
                <DT><A HREF="https://auth.com" ADD_DATE="1790000004">Auth</A>
            </DL><p>
            <DT><H3 ADD_DATE="1790000005">Empty</H3>
            <DL><p>
            </DL><p>
            <DT><A HREF="https://loose.com" ADD_DATE="1790000006">Loose</A>
        </DL><p>
    </DL><p>

    """, "shelves' emoji aren't written; the tree's own order (folders and pages as they sit) is kept")
  }

  func testOnlyTheFirstShelfNamedBarIsTheToolbarFolderAndARenamedOneIsAFolder() {
    let library = BrowserLibrary()
    let first = library.addShelf(title: "Work", at: t0)
    let bar = library.addShelf(title: " bar ", at: t0)
    let second = library.addShelf(title: "Bar", at: t0)
    for (i, shelf) in [first, bar, second].enumerated() { library.placePage(url: url("https://\(i).com"), title: "\(i)", in: shelf.id, at: t0) }
    var html = ShelfExport.html(library.shelfTree).html
    XCTAssertEqual(html.components(separatedBy: "PERSONAL_TOOLBAR_FOLDER").count, 2, "one toolbar folder")
    XCTAssertTrue(html.contains("<H3 ADD_DATE=\"1790000000\" PERSONAL_TOOLBAR_FOLDER=\"true\">bar</H3>"), html)

    library.renameShelfItem(bar.id, to: "Pinned")
    library.renameShelfItem(second.id, to: "Reading")
    html = ShelfExport.html(library.shelfTree).html
    XCTAssertFalse(html.contains("PERSONAL_TOOLBAR_FOLDER"), "no shelf named Bar: no toolbar folder")
  }

  func testTitlesAndAddressesAreEscapedAndTitlesStayOnOneLine() {
    let library = BrowserLibrary()
    let shelf = library.addShelf(title: "R&D <new>", at: t0)
    library.placePage(url: url("https://a.com/search?q=tom&lang='en'"), title: "<b>\"Tom & Jerry's\"</b>\nPart 2\tend", in: shelf.id, at: t0)
    library.placePage(url: url("https://untitled.com/docs"), title: "  ", in: shelf.id, at: t0)
    let html = ShelfExport.html(library.shelfTree).html
    XCTAssertTrue(html.contains(">R&amp;D &lt;new&gt;</H3>"), html)
    XCTAssertTrue(html.contains(
      "<A HREF=\"https://a.com/search?q=tom&amp;lang=&#39;en&#39;\" ADD_DATE=\"1790000000\">&lt;b&gt;&quot;Tom &amp; Jerry&#39;s&quot;&lt;/b&gt; Part 2 end</A>"),
      html)
    XCTAssertTrue(html.contains(">untitled.com/docs</A>"), "a page with no title is named as its card shows it")
  }

  func testDatesAreWholeUnixSecondsFromWhenEachWasAdded() {
    let library = BrowserLibrary()
    let shelf = library.addShelf(title: "Old", at: Date(timeIntervalSince1970: 1_000_000_000.9))
    library.placePage(url: url("https://old.com"), title: "Old", in: shelf.id, at: Date(timeIntervalSince1970: 946_684_800.5))
    library.placePage(url: url("https://ancient.com"), title: "Before 1970", in: shelf.id, at: Date(timeIntervalSince1970: -5))
    let html = ShelfExport.html(library.shelfTree).html
    XCTAssertTrue(html.contains("<H3 ADD_DATE=\"1000000000\">Old</H3>"), html)
    XCTAssertTrue(html.contains("ADD_DATE=\"946684800\">Old</A>"), html)
    XCTAssertTrue(html.contains("ADD_DATE=\"0\">Before 1970</A>"), "never negative")
  }

  func testEmptyShelvesStillMakeAValidFileButTheCommandSaysTheresNothingToExport() {
    let library = BrowserLibrary()
    XCTAssertEqual(ShelfExport.html(library.shelfTree), ShelfExport.File(html: Self.header + "</DL><p>\n", pages: 0))
    library.saveToUnsorted(url: url("https://a.com"), title: "A", at: t0)
    library.clearUnsorted()
    library.addShelf(title: "Empty", at: t0)
    XCTAssertFalse(library.hasShelvedPages)
    XCTAssertFalse(ShelfExport.html(library.shelfTree).html.contains("Unsorted"), "an empty Unsorted isn't written")

    let context = PreviewCommandContext.sample()
    context.shelfLibrary = library
    let env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
    env.run(.exportShelves)
    XCTAssertEqual(context.toasts.last?.title, "No bookmarks to export yet")
    XCTAssertFalse(context.log.contains("exportShelves"), "no save panel")

    let shelf = library.shelves[0]
    library.placePage(url: url("https://a.com"), title: "A", in: shelf.id, at: t0)
    env.run(.exportShelves)
    XCTAssertEqual(context.log.last, "exportShelves", "the save panel, then the file")
  }

  func testTheCommandIsInCommandKAsExportBookmarks() throws {
    let context = PreviewCommandContext.sample()
    context.shelfLibrary = BrowserLibrary()
    let env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
    let row = try XCTUnwrap(env.row(.exportShelves))
    XCTAssertEqual(row.title, "Export bookmarks")
    XCTAssertFalse(row.disabled)
  }

  func testTheDefaultFileNameIsDatedOnTheMacsDay() throws {
    let utc = try XCTUnwrap(TimeZone(identifier: "UTC"))
    let tokyo = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
    let lateOnTheFifteenth = Date(timeIntervalSince1970: 1_794_787_200 - 3600) // 2026-11-15 23:00 UTC
    XCTAssertEqual(ShelfExport.defaultFileName(now: lateOnTheFifteenth, timeZone: utc), "Dew Bookmarks 2026-11-15.html")
    XCTAssertEqual(ShelfExport.defaultFileName(now: lateOnTheFifteenth, timeZone: tokyo), "Dew Bookmarks 2026-11-16.html")
  }

  func testTheDoneToastCountsBookmarksAndShowsTheFile() {
    let toast = ShelfExport.doneToast(pages: 1, fileName: "Dew Bookmarks 2026-11-16.html") {}
    XCTAssertEqual(toast.title, "Exported 1 bookmark")
    XCTAssertEqual(toast.text, "Dew Bookmarks 2026-11-16.html")
    XCTAssertEqual(toast.action?.title, "Show in Finder")
    XCTAssertEqual(ShelfExport.doneToast(pages: 20_000, fileName: "x") {}.title, "Exported 20000 bookmarks")
  }

  // MARK: Reading it back

  /// Reads the file back the way a browser's importer does (folders by `<H3>`, their lists by `<DL>`, pages by `<A>`,
  /// entities decoded), into the same lines `outline` gives for Shelves: nesting, order, titles, addresses, dates and the
  /// toolbar flag all come back.
  func testTheFileReadsBackAsTheSameTree() throws {
    let library = try sampleLibrary()
    let deep = try XCTUnwrap(library.addShelfFolder(title: "Q&A \"FAQ\"", in: try XCTUnwrap(library.shelves.last).id, at: t0 + 7))
    library.placePage(url: url("https://faq.com/?a=1&b=2#top"), title: "It's <here>", in: deep.id, at: t0 + 8)
    let file = ShelfExport.html(library.shelfTree)
    XCTAssertEqual(try Self.readBack(file.html), Self.outline(library))
  }

  /// Shelves as lines: "  folder Name @date [toolbar]" / "  page Title <url> @date", indented by depth.
  private static func outline(_ library: BrowserLibrary) -> [String] {
    var lines: [String] = []
    let tree = library.shelfTree
    func walk(_ item: ShelfItem, name: String, depth: Int, toolbar: Bool) {
      let pad = String(repeating: "  ", count: depth)
      switch item.kind {
      case .page:
        lines.append("\(pad)page \(item.displayTitle) <\(item.url!.absoluteString)> @\(Int(item.addedAt.timeIntervalSince1970))")
      case .folder:
        lines.append("\(pad)folder \(name) @\(Int(item.addedAt.timeIntervalSince1970))\(toolbar ? " toolbar" : "")")
        for child in tree.childrenOf(item.id) { walk(child, name: ShelfTree.folderName(child), depth: depth + 1, toolbar: false) }
      }
    }
    if let unsorted = library.unsortedShelf, !library.unsortedPages.isEmpty { walk(unsorted, name: "Unsorted", depth: 0, toolbar: false) }
    for shelf in library.shelves { walk(shelf, name: shelf.title, depth: 0, toolbar: shelf.title == "Bar") }
    return lines
  }

  private static func readBack(_ html: String) throws -> [String] {
    func decode(_ s: Substring) -> String {
      s.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
        .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#39;", with: "'").replacingOccurrences(of: "&amp;", with: "&")
    }
    func attribute(_ name: String, in tag: Substring) -> String? {
      guard let start = tag.range(of: "\(name)=\"") else { return nil }
      let rest = tag[start.upperBound...]
      return rest.firstIndex(of: "\"").map { decode(rest[..<$0]) }
    }
    var lines: [String] = []
    var depth = -1
    for raw in html.split(separator: "\n") {
      let line = raw.drop { $0 == " " }
      if line.hasPrefix("<DL>") {
        depth += 1
      } else if line.hasPrefix("</DL>") {
        depth -= 1
      } else if line.hasPrefix("<DT><H3"), let close = line.firstIndex(of: ">").flatMap({ line[line.index(after: $0)...].firstIndex(of: ">") }),
                let end = line.range(of: "</H3>") {
        let tag = line[..<close]
        let name = decode(line[line.index(after: close)..<end.lowerBound])
        let toolbar = attribute("PERSONAL_TOOLBAR_FOLDER", in: tag) == "true"
        lines.append("\(String(repeating: "  ", count: depth))folder \(name) @\(attribute("ADD_DATE", in: tag) ?? "?")\(toolbar ? " toolbar" : "")")
      } else if line.hasPrefix("<DT><A"), let close = line.dropFirst(4).firstIndex(of: ">"), let end = line.range(of: "</A>") {
        let tag = line[..<close]
        let title = decode(line[line.index(after: close)..<end.lowerBound])
        lines.append("\(String(repeating: "  ", count: depth))page \(title) <\(attribute("HREF", in: tag) ?? "?")> @\(attribute("ADD_DATE", in: tag) ?? "?")")
      }
    }
    XCTAssertEqual(depth, -1, "every list closed")
    return lines
  }

  // MARK: Speed

  /// 20,000 pages (Unsorted 500, 20 shelves of 10 folders two levels deep): the copy taken on the main actor, and the
  /// file built off it.
  func testTwentyThousandPagesExportWithoutHoldingTheMainActor() async throws {
    let library = BrowserLibrary()
    var items: [ShelfItem] = [ShelfItem(id: ShelfItem.unsortedID, parentID: nil, sortKey: 0, kind: .folder, title: "Unsorted", addedAt: t0)]
    for i in 0..<500 {
      items.append(ShelfItem(parentID: ShelfItem.unsortedID, sortKey: Double(i), kind: .page, title: "Unsorted \(i) & more",
                             url: url("https://u\(i).example.com/?a=1&b=2"), addedAt: t0))
    }
    var pages = 500
    for s in 0..<20 {
      let shelf = ShelfItem(id: "s\(s)", parentID: nil, sortKey: Double(s + 1), kind: .folder, title: s == 0 ? "Bar" : "Shelf \(s)", addedAt: t0)
      items.append(shelf)
      for f in 0..<10 {
        let folder = ShelfItem(id: "s\(s)f\(f)", parentID: shelf.id, sortKey: Double(f), kind: .folder, title: "Folder \(f)", addedAt: t0)
        let sub = ShelfItem(id: "s\(s)f\(f)sub", parentID: folder.id, sortKey: 1000, kind: .folder, title: "Sub", addedAt: t0)
        items += [folder, sub]
        for p in 0..<98 {
          items.append(ShelfItem(parentID: p < 50 ? folder.id : sub.id, sortKey: Double(p), kind: .page, title: "Page <\(p)>",
                                 url: url("https://s\(s).example.com/\(f)/\(p)"), addedAt: t0))
          pages += 1
        }
      }
    }
    library.addShelfItems(items)
    XCTAssertGreaterThanOrEqual(pages, 20_000)

    // Cold: no folder index yet (as right after an import), so the export sorts the rows itself, off the main actor.
    library.shelfIndexCache = nil
    // What `exportShelves` does on the main actor before it hands off: copy the rows and the (missing) index.
    let copyStart = Date()
    let rows = library.shelfItems, index = library.shelfIndexCache
    let held = Date().timeIntervalSince(copyStart)
    XCTAssertEqual(rows.count, items.count)
    XCTAssertNil(index)
    let start = Date()
    let file = await library.exportShelves()
    let total = Date().timeIntervalSince(start)
    XCTAssertEqual(file.pages, pages)
    XCTAssertEqual(file, ShelfExport.html(library.shelfTree), "the same file as from the library's own tree")
    let buildStart = Date()
    _ = ShelfExport.html(library.shelfTree)
    let build = Date().timeIntervalSince(buildStart)
    XCTAssertEqual(try Self.readBack(file.html).count, items.count, "every row reads back")
    // Measured on a test Mac (M1, Debug) and written to the run's log: XCTest's -quiet drops print().
    NSLog("ShelfExportTests 20k: %d pages, %d KB; export %d ms in all, its main-actor copy %d ms; build alone (warm index) %d ms",
          pages, file.html.utf8.count / 1024, Int(total * 1000), Int(held * 1000), Int(build * 1000))
    XCTAssertLessThan(held, 0.05, "the copy is all the main actor does")
    XCTAssertLessThan(total, 3, "the file is built in a few seconds at most")
    XCTAssertLessThan(build, 3)
  }
}
