import XCTest
@testable import DewCore

/// Help's mouse and trackpad actions are the code's (`DewPointerActions`: "the general fix", not a page
/// for Peek alone): every click, drag, drop, swipe or menu handler in Sources says which action it is, so a new one
/// without a mark fails here, and so does a mark naming nothing or an action marked nowhere.
@MainActor
final class DewPointerActionsTests: XCTestCase {
  static var checkout: URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent()
  }
  static var sources: URL { checkout.appendingPathComponent("Sources") }
  /// The private side's sources (docs/public-repo.md), when the checkout has them: its handlers are marked there.
  static var privateSources: URL? {
    let url = checkout.appendingPathComponent("Private/Sources")
    return FileManager.default.fileExists(atPath: url.path) ? url : nil
  }

  /// Where the person isn't: tests, dev tools, the input `dew ui` and E2E send, the mock engine.
  static let skipped = try! NSRegularExpression(pattern: #"/(Testing|DevTools|E2E)/|E2EVirtualPointer|WindowInput\.swift|MockBrowserEngine|HarnessSupport|SelfTest"#)

  /// What handles a pointer: a context menu, a double-click, a drag or drop, a middle-click, a swipe, a scroll, a hover,
  /// a mouse override or tracking area, an event monitor that isn't for keys alone, a window's or the app's `sendEvent`
  /// (main's click outside a new workspace's settings came in there), keys held at a click
  /// (`NSApp.currentEvent`'s or a link's), and the forms Dew doesn't use yet (`.draggable`, `.dropDestination`, the
  /// pan, press, magnification and rotation recognizers, AppKit's drag destinations).
  static let handler = try! NSRegularExpression(pattern: [
    #"\.contextMenu( \{|\()"#, #"override func menu\(for"#, #"contextMenuProviders\[[^\]]*\] ="#,
    #"TapGesture\(count: [2-9]"#, #"clickCount (>=|==|>) [12]"#, #"DragGesture\("#, #"\.onDrop\("#, #"\.onDrag( \{|\()"#,
    #"\.draggable\("#, #"\.dropDestination\("#, #"beginDraggingSession"#, #"registerForDraggedTypes"#, #"func performDragOperation"#,
    #"NS(Click|Pan|Press|Magnification|Rotation)GestureRecognizer\("#,
    #"override func (scrollWheel|rightMouseDown|otherMouseDown|mouseDown|mouseDragged|mouseUp|otherMouseUp|mouseEntered|mouseMoved|mouseExited|swipe|magnify|rotate|pressureChange)\(with"#,
    #"NSTrackingArea\("#, #"\.onHover( \{|\(perform)"#, #"\.onContinuousHover"#,
    #"add(Local|Global)MonitorForEvents\(matching: (?!(\.keyDown|\.keyUp|\.flagsChanged|\[\.flagsChanged\])[,)])"#,
    #"trackSwipeEvent\("#, #"currentEvent\??\.modifierFlags"#, #"linkClickModifiers\(\)"#, #"onLongPressGesture"#,
    #"LinkClickModifiers\.shared\.current"#, #"override func sendEvent\("#,
  ].joined(separator: "|"))

  static let mark = "// Pointer action: "

  struct Site { var file: String; var line: Int; var ids: [String] }

  /// Every mark in Sources (and Private/Sources), and every handler without one.
  static func scan() throws -> (marks: [Site], unmarked: [String]) {
    var marks: [Site] = [], unmarked: [String] = []
    let files = ([sources] + [privateSources].compactMap { $0 }).flatMap { tree in
      FileManager.default.enumerator(at: tree, includingPropertiesForKeys: nil)!.compactMap { $0 as? URL }
        .filter { $0.pathExtension == "swift" }.map { (tree.path + "/", $0) }
    }
    for (root, url) in files {
      let path = url.path.replacingOccurrences(of: root, with: "")
      guard skipped.firstMatch(in: "/" + path, range: NSRange(location: 0, length: path.utf16.count + 1)) == nil else { continue }
      let lines = try String(contentsOf: url, encoding: .utf8).components(separatedBy: "\n")
      func marked(_ text: String) -> [String]? {
        guard let range = text.range(of: mark) else { return nil }
        let rest = text[range.upperBound...]
        // `none` says why: "none — the press look".
        if rest.hasPrefix("none") { return rest.dropFirst(4).trimmingCharacters(in: CharacterSet(charactersIn: " —-:")).isEmpty ? ["none without a reason"] : [] }
        return rest.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
      }
      for (i, line) in lines.enumerated() {
        if let ids = marked(line) { marks.append(Site(file: path, line: i + 1, ids: ids)) }
        let code = line.trimmingCharacters(in: .whitespaces)
        guard !code.hasPrefix("//"), handler.firstMatch(in: line, range: NSRange(location: 0, length: line.utf16.count)) != nil else { continue }
        // The mark: on the line, or in the comments right above it.
        var found = marked(line) != nil
        var j = i - 1
        while !found, j >= 0, lines[j].trimmingCharacters(in: .whitespaces).hasPrefix("//") {
          found = marked(lines[j]) != nil
          j -= 1
        }
        if !found { unmarked.append("\(path):\(i + 1): \(code.prefix(90))") }
      }
    }
    return (marks, unmarked)
  }

  func testEveryPointerHandlerSaysWhichActionItIs() throws {
    let (marks, unmarked) = try Self.scan()
    XCTAssertGreaterThan(marks.count, 50, "Sources at \(Self.sources.path)")
    XCTAssertEqual(unmarked, [], """
      Mark each with `\(Self.mark)<id>` (an action in DewPointerActions.all, added there if it's new, so Help lists it) \
      or `\(Self.mark)none — why` when the person doesn't do anything with it (a press look, plumbing).
      """)
    let ids = Set(DewPointerActions.all.map(\.id))
    XCTAssertEqual(ids.count, DewPointerActions.all.count, "ids are unique")
    for site in marks {
      for id in site.ids { XCTAssertTrue(ids.contains(id), "\(site.file):\(site.line) marks \(id), which isn't in DewPointerActions.all") }
    }
    let marked = Set(marks.flatMap(\.ids))
    let native = Set(DewPointerActions.all.filter(\.native).map(\.id))
    // Without Private/ (the public repository) the private side's handlers aren't here to be found.
    if Self.privateSources != nil {
      XCTAssertEqual(ids.subtracting(marked).subtracting(native), [], "actions marked nowhere in Sources: what handles them?")
    }
    XCTAssertEqual(native.intersection(marked), [], "an action Dew's code handles isn't native")
  }

  func testWhatTheyNameExists() {
    let commands = Set(CommandRegistry.standard.ids)
    for action in DewPointerActions.all {
      for command in action.commands { XCTAssertTrue(commands.contains(command), "\(action.id) names command \(command)") }
      for key in action.settings { XCTAssertNotNil(DewSettings.setting(key), "\(action.id) names setting \(key)") }
    }
  }
}
