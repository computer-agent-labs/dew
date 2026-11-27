@testable import DewCore
import Observation
import XCTest

private final class WatchListChange: @unchecked Sendable { var value = false }

/// Errors on watched local pages: which count, where they are in the project through the dev server's source maps, what
/// an agent is handed, and the per-project opt-in.
@MainActor
final class LocalPageErrorTests: XCTestCase {
  let origin = "http://localhost:5173"
  let folder = URL(fileURLWithPath: "/Users/dev/code/shop/apps/web")
  let root = URL(fileURLWithPath: "/Users/dev/code/shop")

  // MARK: Which errors count

  func testOnlyThePagesOwnCodesErrorsCount() {
    let at = Date()
    struct Row { var label: String; var entry: DewConsoleEntry; var counts: Bool; var script: String? = nil; var line: Int? = nil }
    let rows: [Row] = [
      Row(label: "an uncaught exception in the project's code",
          entry: DewConsoleEntry(time: at, level: .error, kind: "exception", text: "Uncaught TypeError: Cannot read properties of undefined (reading 'total')",
                                 stack: ["at Cart (http://localhost:5173/src/Cart.tsx?t=1700:42:7)", "at renderWithHooks (http://localhost:5173/node_modules/.vite/deps/react-dom.js?v=1:11:2)"]),
          counts: true, script: "http://localhost:5173/src/Cart.tsx?t=1700", line: 42),
      Row(label: "console.error from React, the component's frame below the dependency's",
          entry: DewConsoleEntry(time: at, level: .error, kind: "error", text: "Warning: Each child in a list should have a unique \"key\" prop.",
                                 stack: ["at printWarning (http://localhost:5173/node_modules/.vite/deps/react.js?v=1:200:3)", "at List (http://localhost:5173/src/List.tsx:8:15)"]),
          counts: true, script: "http://localhost:5173/src/List.tsx", line: 8),
      Row(label: "only a dependency's frames: still the server's, no place",
          entry: DewConsoleEntry(time: at, level: .error, kind: "error", text: "[vite] failed to connect to websocket",
                                 stack: ["at http://localhost:5173/@vite/client:535:18"]),
          counts: true),
      Row(label: "an extension's error", entry: DewConsoleEntry(time: at, level: .error, kind: "exception", text: "Uncaught Error: x",
                                                               stack: ["at chrome-extension://abc/content.js:1:1"]), counts: false),
      Row(label: "another site's script", entry: DewConsoleEntry(time: at, level: .error, kind: "exception", text: "Uncaught ReferenceError: ga",
                                                                stack: ["at https://www.googletagmanager.com/gtag/js:3:4"]), counts: false),
      Row(label: "the browser's own message", entry: DewConsoleEntry(time: at, level: .error, kind: "network", text: "Failed to load resource: 404",
                                                                    url: "http://localhost:5173/favicon.ico"), counts: false),
      Row(label: "a warning", entry: DewConsoleEntry(time: at, level: .warning, kind: "warning", text: "deprecated",
                                                    stack: ["at App (http://localhost:5173/src/App.tsx:1:1)"]), counts: false),
      Row(label: "the page's origin only inside another address", entry: DewConsoleEntry(time: at, level: .error, kind: "exception", text: "Uncaught Error",
                                                              stack: ["at https://cdn.test/x.js?from=http://localhost:5173/src/App.tsx:1:1"]), counts: false),
      Row(label: "a linked workspace package Vite serves from outside its root",
          entry: DewConsoleEntry(time: at, level: .error, kind: "exception", text: "Uncaught Error: ui",
                                 stack: ["at Button (http://localhost:5173/@fs/Users/dev/code/shop/packages/ui/Button.tsx:4:2)"]),
          counts: true, script: "http://localhost:5173/@fs/Users/dev/code/shop/packages/ui/Button.tsx", line: 4),
      Row(label: "another port's page", entry: DewConsoleEntry(time: at, level: .error, kind: "exception", text: "Uncaught Error",
                                                              stack: ["at http://localhost:51730/src/App.tsx:1:1"]), counts: false),
      Row(label: "a stackless exception at the page's own script",
          entry: DewConsoleEntry(time: at, level: .error, kind: "exception", text: "Uncaught SyntaxError: Unexpected token",
                                 url: "http://localhost:5173/src/main.ts", line: 3, column: 1),
          counts: true, script: "http://localhost:5173/src/main.ts", line: 3),
    ]
    for row in rows {
      let error = LocalPageErrors.error(from: row.entry, origin: origin)
      XCTAssertEqual(error != nil, row.counts, row.label)
      if let script = row.script {
        XCTAssertEqual(error?.script?.absoluteString, script, row.label)
        XCTAssertEqual(error?.line, row.line, row.label)
      }
    }
  }

  func testTheSameErrorAgainCountsOnTheOneShown() {
    var list: [LocalPageError] = []
    let error = LocalPageError(time: Date(), message: "Uncaught Error: boom", exception: true, stack: [],
                               script: URL(string: "http://localhost:5173/src/App.tsx"), line: 3, column: 9)
    XCTAssertTrue(LocalPageErrors.add(error, to: &list))
    var again = error
    again.id = UUID()
    XCTAssertFalse(LocalPageErrors.add(again, to: &list), "a render loop's error each frame")
    XCTAssertEqual(list.count, 1)
    XCTAssertEqual(list[0].repeats, 2)
    for i in 0..<LocalPageErrors.limit + 5 {
      _ = LocalPageErrors.add(LocalPageError(time: Date(), message: "e\(i)", exception: false, stack: [], script: nil, line: nil, column: nil), to: &list)
    }
    XCTAssertEqual(list.count, LocalPageErrors.limit, "the oldest go")
    XCTAssertEqual(list.last?.message, "e\(LocalPageErrors.limit + 4)")
  }

  // MARK: Where it is in the project

  func testSourceMapsSayWhereInTheProject() throws {
    // Generated line 1 → source line 1; line 2 col 1 → source line 2 col 1, col 5 → source line 2 col 5; line 3 col 1 →
    // the second source's line 10 col 3.
    let json = #"{"version":3,"sources":["Cart.tsx","../lib/money.ts"],"sourceRoot":"/src/","mappings":"AAAA;AACA,IAAI;ACQF"}"#
    let map = try XCTUnwrap(SourceMap(json: Data(json.utf8)))
    XCTAssertEqual(map.place(line: 2, column: 7), SourceMap.Place(source: "Cart.tsx", line: 2, column: 5))
    XCTAssertEqual(map.place(line: 2, column: 1), SourceMap.Place(source: "Cart.tsx", line: 2, column: 1))
    XCTAssertEqual(map.place(line: 3, column: 1), SourceMap.Place(source: "../lib/money.ts", line: 10, column: 3))
    XCTAssertNil(map.place(line: 9, column: 1), "past the map")
    XCTAssertNil(SourceMap(json: Data(#"{"version":3,"sources":[],"mappings":"!!"}"#.utf8)), "not a map")

    let script = "export const x = 1\n//# sourceMappingURL=data:application/json;base64,\(Data(json.utf8).base64EncodedString())\n"
    let written = try XCTUnwrap(SourceMap.mappingURL(in: script))
    XCTAssertNotNil(SourceMap.inline(written).flatMap(SourceMap.init(json:)), "Vite's inline map")
    XCTAssertEqual(SourceMap.mappingURL(in: "x()\n//# sourceMappingURL=main.js.map"), "main.js.map")
    XCTAssertNil(SourceMap.mappingURL(in: "x()"))

    let mapURL = try XCTUnwrap(URL(string: "http://localhost:5173/src/Cart.tsx?t=1"))
    func file(_ source: String, sourceRoot: String? = nil) -> String? {
      SourceMap.file(for: source, sourceRoot: sourceRoot, mapURL: mapURL, folder: folder, root: root)?.path
    }
    XCTAssertEqual(file("Cart.tsx"), "/Users/dev/code/shop/apps/web/src/Cart.tsx", "relative to the map's address, in the server's folder")
    XCTAssertEqual(file("Cart.tsx", sourceRoot: "/src/"), "/Users/dev/code/shop/apps/web/src/Cart.tsx", "with its sourceRoot")
    XCTAssertEqual(file("webpack://shop/./src/Cart.tsx"), "/Users/dev/code/shop/apps/web/src/Cart.tsx")
    XCTAssertEqual(file("/Users/dev/code/shop/packages/ui/Button.tsx"), "/Users/dev/code/shop/packages/ui/Button.tsx", "in the work tree")
    XCTAssertNil(file("/Users/dev/code/shop/node_modules/react/index.js"), "a dependency")
    XCTAssertNil(file("/Users/dev/elsewhere/a.ts"), "outside the project")
    XCTAssertNil(file("webpack://shop/webpack/bootstrap"), "the bundler's own")
    XCTAssertEqual(file("/@fs/Users/dev/code/shop/packages/ui/Button.tsx"), "/Users/dev/code/shop/packages/ui/Button.tsx", "Vite's /@fs/ in the work tree")
    XCTAssertNil(file("/@fs/Users/dev/code/shop/node_modules/react/index.js"))

    // A big map: only the line asked for is decoded (every other line's segments are read past, not kept).
    let big = (0..<50_000).map { _ in "AACA" }.joined(separator: ";")
    let bigMap = try XCTUnwrap(SourceMap(json: Data(#"{"version":3,"sources":["a.ts"],"mappings":"AAAA;\#(big)"}"#.utf8)))
    XCTAssertEqual(bigMap.place(line: 50_001, column: 1)?.line, 50_001)
    XCTAssertLessThan(bigMap.byteCount, 300_000, "it holds its mappings as sent")

    let served = LocalPageErrors.servedFile(mapURL, folder: folder, root: root, exists: { $0.path.hasSuffix("/src/Cart.tsx") })
    XCTAssertEqual(served?.path, "/Users/dev/code/shop/apps/web/src/Cart.tsx", "without a map: the address's path")
    XCTAssertNil(LocalPageErrors.servedFile(try XCTUnwrap(URL(string: "http://localhost:5173/@vite/client")), folder: folder, root: root, exists: { _ in true }))
  }

  // MARK: What an agent gets

  func testTheHandoffNamesTheErrorAndWhereButNotThePage() throws {
    var error = LocalPageError(time: Date(), message: "Uncaught TypeError: x is undefined", exception: true,
                               stack: ["at Cart (http://localhost:5173/src/Cart.tsx?token=s3cr3t:42:7)"],
                               script: URL(string: "http://localhost:5173/src/Cart.tsx"), line: 42, column: 7, repeats: 3)
    error.file = folder.appendingPathComponent("src/Cart.tsx")
    error.fileLine = 40
    error.fileColumn = 5
    var project = LocalProject(folder: folder, name: "shop-web", branch: "fix-cart")
    project.root = root
    let text = LocalPageErrors.handoff(error, page: URL(string: "http://localhost:5173/cart?session=abc123"), project: project)
    XCTAssertTrue(text.contains("Uncaught TypeError: x is undefined"))
    XCTAssertTrue(text.contains("apps/web/src/Cart.tsx:40:5"), text)
    XCTAssertTrue(text.contains("(3 times)"))
    XCTAssertTrue(text.contains("/Users/dev/code/shop/apps/web") && text.contains("fix-cart"))
    XCTAssertFalse(text.contains("s3cr3t") || text.contains("abc123"), "secrets in addresses are left out: \(text)")
    error.message = "Error: failed " + String(repeating: "{\"user\":\"x\"} ", count: 1_000)
    let long = LocalPageErrors.handoff(error, page: nil, project: project)
    XCTAssertLessThan(long.count, LocalPageErrors.handoffMessage + 1_000, "a logged object's preview is cut")
  }

  func testWatchingIsOptInPerProject() {
    let defaults = UserDefaults(suiteName: "LocalPageErrorTests.\(UUID().uuidString)")!
    let list = LocalErrorWatchList(defaults: defaults)
    XCTAssertFalse(list.watches(folder), "off until the person turns it on")
    // What reads it redraws when the switch flips (the card's errors section).
    let redrawn = WatchListChange()
    withObservationTracking { _ = list.watches(folder) } onChange: { redrawn.value = true }
    list.set(folder, watched: true)
    XCTAssertTrue(redrawn.value, "turning it on is observed")
    XCTAssertTrue(LocalErrorWatchList(defaults: defaults).watches(folder), "kept on the Mac")
    XCTAssertFalse(list.watches(root), "only that project")
    list.set(folder, watched: false)
    XCTAssertFalse(LocalErrorWatchList(defaults: defaults).watches(folder))
    list.set(folder, watched: true)
    list.clear()
    XCTAssertFalse(LocalErrorWatchList(defaults: defaults).watches(folder), "the switch off forgets it")
  }
}
