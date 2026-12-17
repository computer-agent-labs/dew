#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import Carbon.HIToolbox
import DewCore

/// `ScrollHover`, the hover every scrolling list in Dew reads from the pointer: rows a scroll moves under or out from under
/// a still pointer get their enter or exit from AppKit late, out of order or not at all, so a hover kept by each row lit
/// rows that slid away and missed the one under the pointer. Driven on lists of its own in a test window, in each of the
/// shapes the app's lists take (one list's rows up and down or sideways, `.window` or `.frontmost`, rows spread through a
/// page signed up with `ScrollHoverRows`), and on a Dew menu, whose highlight is also the arrow keys' selection.
extension UISuites {
  func addScrollHoverTests(_ s: E2ESuite) {
    s.test("scroll hover: only the row under a still pointer is lit as its list scrolls, up and down or sideways, by wheel and trackpad",
           requires: [.shellDriver]) { ctx in
      let w = try await ctx.testWindow("scroll hover", size: NSSize(width: 520, height: 420), foreground: true)
      let content = try ctx.unwrap(w.contentView, "content")

      for (pointer, sideways) in [(ScrollHoverProbe.Pointer.window, false), (.frontmost, false), (.window, true), (.frontmost, true)] {
        let name = "\(pointer == .window ? "window" : "frontmost") \(sideways ? "sideways" : "up and down")"
        let probe = ScrollHoverProbe(frame: NSRect(x: 40, y: 60, width: 360, height: 240), sideways: sideways, pointer: pointer)
        content.addSubview(probe.scroll)
        defer { probe.scroll.removeFromSuperview() }
        await ctx.sleep(0.2)

        // The pointer rests on the third whole row.
        let start = try ctx.unwrap(probe.wholeRows().dropFirst(2).first, "\(name): a whole row")
        let middle = start.convert(NSPoint(x: start.bounds.midX, y: start.bounds.midY), to: nil)
        await E2EInput.hover(to: middle, in: w)
        try await ctx.waitUntil("\(name): the row under the pointer lights", timeout: 3) { probe.lit() == [start.key] }

        // Two rows' worth each way, by wheel lines and by trackpad pixels.
        let pitch = sideways ? ScrollHoverProbe.width : ScrollHoverProbe.height
        for (step, delta, wheel) in [("wheel on", -6.0, true), ("trackpad on", -2 * pitch, false), ("wheel back", 6.0, true),
                                     ("trackpad back", 2 * pitch, false)] {
          let before = probe.under(middle)
          let (dx, dy) = sideways ? (CGFloat(delta), CGFloat(0)) : (CGFloat(0), CGFloat(delta))
          if wheel {
            E2EInput.scroll(dx: dx, dy: dy, at: middle, in: w, precise: false)
          } else {
            // Pixels a few at a time, at a trackpad's 120 a second.
            for _ in 0..<24 {
              E2EInput.scroll(dx: dx / 24, dy: dy / 24, at: middle, in: w)
              await E2EInput.settle(1.0 / 120)
            }
          }
          await ctx.sleep(0.3)
          let under = probe.under(middle)
          try ctx.require(under != nil && under != before, "\(name), \(step): the list scrolled another row under the pointer")
          ctx.expectEqual(probe.lit(), [under!], "\(name), \(step): only the row now under the still pointer is lit")
        }

        // The pointer moves to the next row (its own enter and exit), then a scroll brings the first row back under it:
        // the hover is the list's, so the row that came back lights (rows lighting themselves left it dark).
        let a = try ctx.unwrap(probe.under(middle), "\(name): the row under the pointer")
        let b = try ctx.unwrap(probe.wholeRows().first { $0.key == a + 1 }, "\(name): the next row")
        await E2EInput.hover(to: b.convert(NSPoint(x: b.bounds.midX, y: b.bounds.midY), to: nil), in: w)
        try await ctx.waitUntil("\(name): the next row lights under the moved pointer", timeout: 2) { probe.lit() == [a + 1] }
        let back = b.convert(NSPoint(x: b.bounds.midX, y: b.bounds.midY), to: nil)
        let (dx, dy) = sideways ? (-pitch, CGFloat(0)) : (CGFloat(0), -pitch)
        E2EInput.scroll(dx: -dx, dy: -dy, at: back, in: w)
        await ctx.sleep(0.3)
        ctx.expectEqual(probe.lit(), probe.under(back).map { [$0] } ?? [], "\(name): the row a scroll brought back under the pointer is lit")

        // Rows made again under the still pointer, with the same keys and then with others: the one under it is lit.
        probe.rebuild(offset: 0)
        try await ctx.waitUntil("\(name): rows made again with the same keys keep the hover", timeout: 2) {
          probe.lit() == (probe.under(back).map { [$0] } ?? [])
        }
        probe.rebuild(offset: 100)
        try await ctx.waitUntil("\(name): rows made again with other keys take the hover under the pointer", timeout: 2) {
          probe.lit() == (probe.under(back).map { [$0] } ?? [])
        }

        // Asked for again and again in one turn (layout passes), it reads the pointer once.
        let samples = probe.samples
        for _ in 0..<5 { probe.hover.syncSoon() }
        await ctx.sleep(0.1)
        ctx.expectEqual(probe.samples - samples, 1, "\(name): five asks in one turn read the pointer once")
      }

      // Rows spread through a page, signed up with the scroll view they're in (`ScrollHoverRows`): one sample per scroll
      // serves them all, and only the one under the still pointer is lit.
      let page = ScrollHoverPageProbe(frame: NSRect(x: 40, y: 60, width: 360, height: 240))
      content.addSubview(page.scroll)
      defer { page.scroll.removeFromSuperview() }
      await ctx.sleep(0.2)
      let first = try ctx.unwrap(page.rows.filter { page.whole($0) }.dropFirst(2).first, "page: a whole row")
      let point = first.convert(NSPoint(x: first.bounds.midX, y: first.bounds.midY), to: nil)
      await E2EInput.hover(to: point, in: w)
      try await ctx.waitUntil("page: the row under the pointer lights", timeout: 3) { page.lit() == [first] }
      var last = [first]
      for (step, delta) in [("down", -2 * ScrollHoverProbe.height), ("back up", 2 * ScrollHoverProbe.height)] {
        await E2EInput.smoothScroll(dy: delta, at: point, in: w, duration: 0.2)
        await ctx.sleep(0.3)
        let under = page.rows.filter { $0.bounds.contains($0.convert(point, from: nil)) }
        try ctx.require(under.count == 1 && under != last, "page, \(step): another row came under the pointer")
        ctx.expectEqual(page.lit(), under, "page, \(step): only the row under the still pointer is lit")
        last = under
      }
      // The lit row leaving its window lets go, so it doesn't come back lit when it's put back.
      if let row = last.first, let group = row.superview {
        row.removeFromSuperview()
        ctx.expect(!row.lit, "page: the lit row taken out of its window isn't drawn lit")
        group.addSubview(row)
      }
    }

    // A Dew menu's highlight is also the arrow keys' selection: a wheel or trackpad scroll gives it to the row under the
    // pointer, the keys take it back, and a scroll that isn't the pointer's (the keys bringing a row into view) leaves
    // the keys' selection where it is.
    s.test("scroll hover: a Dew menu's selection follows a still pointer as it scrolls, the arrow keys take it back",
           requires: [.shellDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let items = (1...60).map { n in DewMenuItem.button("Row \(n)") {} }
      let list = DewMenuList(app: app, items: items, id: "e2e.scrollHover.menu", label: "Scroll hover", wholeRows: true)
      let anchor = try ctx.unwrap(w.contentView, "anchor")
      list.present(from: anchor) {}
      ctx.onCleanup { list.close() }
      try await ctx.waitUntil("the menu shows", timeout: 3) { list.window?.isVisible == true }
      let menu = try ctx.unwrap(list.window, "menu window")
      ctx.env.registerOwnWindow(menu)
      let clip = try ctx.unwrap(list.e2eScrollView?.contentView, "the menu's clip view")
      await ctx.sleep(0.3)
      @MainActor func whole() -> [(Int, NSRect)] {
        let visible = clip.convert(clip.bounds, to: nil).insetBy(dx: -0.5, dy: -0.5)
        return list.e2eRowFrames.filter { visible.contains($0.value) }.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
      }
      @MainActor func under(_ point: NSPoint) -> Int? { list.e2eRowFrames.first { $0.value.contains(point) }?.key }
      let (startIndex, startFrame) = try ctx.unwrap(whole().dropFirst(3).first, "a whole row")
      let point = NSPoint(x: startFrame.midX, y: startFrame.midY)
      // A first move only arms the hover after the menu appears under a resting pointer (`HoverAfterMove`).
      await E2EInput.hover(to: NSPoint(x: point.x - 6, y: point.y), in: menu)
      await E2EInput.hover(to: point, in: menu)
      try await ctx.waitUntil("the row under the pointer is selected", timeout: 2) { list.e2eSelectedIndex == startIndex }

      // The keys take the selection.
      @MainActor func press(_ code: Int, _ char: Int) {
        let chars = String(Character(UnicodeScalar(UInt16(char))!))
        if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                        windowNumber: menu.windowNumber, context: nil, characters: chars,
                                        charactersIgnoringModifiers: chars, isARepeat: false, keyCode: UInt16(code)) {
          list.keyDown(with: event)
        }
      }
      press(kVK_DownArrow, NSDownArrowFunctionKey)
      press(kVK_DownArrow, NSDownArrowFunctionKey)
      ctx.expectEqual(list.e2eSelectedIndex, startIndex + 2, "↓↓ moves the selection on from the pointer's row")

      // A scroll that isn't the pointer's leaves the keys' selection.
      clip.scroll(to: NSPoint(x: 0, y: clip.bounds.minY + 32))
      list.e2eScrollView?.reflectScrolledClipView(clip)
      await ctx.sleep(0.2)
      ctx.expectEqual(list.e2eSelectedIndex, startIndex + 2, "a scroll that isn't the pointer's keeps the keys' selection")

      // A wheel or trackpad scroll gives it back to the row under the still pointer, and it follows as rows pass.
      for (step, delta, wheel) in [("wheel", CGFloat(-6), true), ("trackpad", CGFloat(-80), false)] {
        if wheel {
          E2EInput.scroll(dy: delta, at: point, in: menu, precise: false)
        } else {
          await E2EInput.smoothScroll(dy: delta, at: point, in: menu, duration: 0.2)
        }
        await ctx.sleep(0.3)
        let row = try ctx.unwrap(under(point), "\(step): a row under the pointer")
        ctx.expectEqual(list.e2eSelectedIndex, row, "\(step): the row under the still pointer is selected")
      }
      let pointerRow = list.e2eSelectedIndex
      press(kVK_UpArrow, NSUpArrowFunctionKey)
      ctx.expectEqual(list.e2eSelectedIndex, pointerRow.map { $0 - 1 }, "↑ takes the selection back from the pointer")
    }

    // ⌘K's arrow keys hide the pointer: a scroll under it, still resting since the keys moved the selection, leaves the
    // keys' row selected (↩ still picks it) until the pointer really moves. From then on the selection follows the rows
    // under the pointer as they scroll.
    s.test("scroll hover: after the keys move ⌘K's selection, a scroll under the resting pointer leaves it until the pointer moves",
           requires: [.shellDriver, .commandDriver]) { ctx in
      _ = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.commandSystem, "command system")
      ctx.onCleanup { system.env.modals.dismiss() }
      system.env.modals.dismiss()
      try await ctx.waitUntil("no bar open", timeout: 3) { system.currentLazySearchModel == nil }
      system.env.modals.present(.lazySearch(LazySearchRequest(filter: .command)))
      try await ctx.waitUntil("⌘K open", timeout: 3) { system.currentLazySearchModel != nil }
      let model = try ctx.unwrap(system.currentLazySearchModel, "the bar's model")
      @MainActor func bar(in view: NSView?) -> LazySearch? {
        guard let view else { return nil }
        return (view as? LazySearch) ?? view.subviews.lazy.compactMap { bar(in: $0) }.first
      }
      @MainActor func bar() -> LazySearch? { NSApp.windows.lazy.compactMap { bar(in: $0.contentView?.superview ?? $0.contentView) }.first }
      try await ctx.waitUntil("its rows laid out", timeout: 3) { (bar()?.e2eRowFrames.count ?? 0) > 20 }
      let card = try ctx.unwrap(bar(), "the bar's view")
      let clip = card.e2eScrollView.contentView
      let window = try ctx.unwrap(clip.window, "its window")
      try ctx.require((card.e2eScrollView.documentView?.frame.height ?? 0) > clip.bounds.height + 200, "the command list scrolls")
      await ctx.sleep(0.3)
      @MainActor func whole() -> [(Int, NSRect)] {
        let visible = clip.convert(clip.bounds, to: nil).insetBy(dx: -0.5, dy: -0.5)
        return card.e2eRowFrames.filter { visible.contains($0.value) }.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
      }
      @MainActor func under(_ point: NSPoint) -> Int? { card.e2eRowFrames.first { $0.value.contains(point) }?.key }
      let (start, startFrame) = try ctx.unwrap(whole().dropFirst(2).first, "a whole row")
      let point = NSPoint(x: startFrame.midX, y: startFrame.midY)
      await E2EInput.hover(to: NSPoint(x: point.x - 6, y: point.y), in: window)
      await E2EInput.hover(to: point, in: window)
      try await ctx.waitUntil("the row under the pointer is selected", timeout: 2) { model.highlightedIndex == start }

      // The keys move the selection on (as ↓↓ do: the model's highlight, moved not by the pointer).
      model.highlightedIndex = start + 2
      await ctx.sleep(0.2)
      let keys = model.highlightedIndex
      ctx.expectEqual(keys, start + 2, "the keys moved the selection")
      // A wheel and a trackpad scroll under the still pointer leave the keys' selection.
      E2EInput.scroll(dy: -6, at: point, in: window, precise: false)
      await ctx.sleep(0.3)
      await E2EInput.smoothScroll(dy: -80, at: point, in: window, duration: 0.2)
      await ctx.sleep(0.3)
      let passed = try ctx.unwrap(under(point), "a row under the still pointer")
      try ctx.require(passed != keys, "the scroll brought another row under the pointer")
      ctx.expectEqual(model.highlightedIndex, keys, "a scroll under the pointer resting since the keys leaves their selection")

      // A real move hands the selection to the pointer: the row it moves onto.
      let next = try ctx.unwrap(whole().first { $0.0 > passed }, "the next whole row")
      let moved = NSPoint(x: next.1.midX, y: next.1.midY)
      await E2EInput.hover(to: moved, in: window)
      try await ctx.waitUntil("the row the pointer moved onto is selected", timeout: 2) { model.highlightedIndex == next.0 }
      // From then on a scroll moves the selection with the rows under the still pointer.
      for (step, delta, wheel) in [("wheel", CGFloat(-6), true), ("trackpad", CGFloat(-80), false)] {
        if wheel {
          E2EInput.scroll(dy: delta, at: moved, in: window, precise: false)
        } else {
          await E2EInput.smoothScroll(dy: delta, at: moved, in: window, duration: 0.2)
        }
        await ctx.sleep(0.3)
        let row = try ctx.unwrap(under(moved), "\(step): a row under the pointer")
        ctx.expectEqual(model.highlightedIndex, row, "\(step): after the move, the row under the still pointer is selected")
      }
    }
  }
}

/// A list of numbered rows in a scroll view of its own, up and down or sideways, with its hover on `ScrollHover`.
@MainActor
final class ScrollHoverProbe {
  typealias Pointer = ScrollHover<Int>.Pointer
  static let height: CGFloat = 30
  static let width: CGFloat = 80

  final class Row: NSView {
    let key: Int
    var lit = false
    var crossed: (() -> Void)?
    private var tracking: NSTrackingArea?
    init(key: Int) {
      self.key = key
      super.init(frame: .zero)
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      // Pointer action: none — the probe's hover
      let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
      addTrackingArea(area)
      tracking = area
    }
    // Pointer action: none — the probe's hover
    override func mouseEntered(with event: NSEvent) { crossed?() }
    // Pointer action: none — the probe's hover
    override func mouseExited(with event: NSEvent) { crossed?() }
  }

  final class Flipped: NSView {
    override var isFlipped: Bool { true }
  }

  let scroll = NSScrollView()
  private let document = Flipped()
  private(set) var rows: [Row] = []
  private let sideways: Bool
  /// How many times the pointer was read.
  private(set) var samples = 0
  private(set) var hover: ScrollHover<Int>!

  init(frame: NSRect, sideways: Bool, pointer: Pointer) {
    self.sideways = sideways
    scroll.frame = frame
    scroll.hasVerticalScroller = !sideways
    scroll.hasHorizontalScroller = sideways
    scroll.documentView = document
    hover = ScrollHover(scroll, pointer: pointer, row: { [weak self] sample in
      self?.samples += 1
      return sample.row(in: self?.rows ?? [])?.key
    }, changed: { [weak self] old, new in
      for row in self?.rows ?? [] where row.key == old || row.key == new { row.lit = row.key == new }
    })
    rebuild(offset: 0)
  }

  /// 40 rows, keyed from `offset`, made again in place. They span what the list shows across (`contentSize`): with scroll
  /// bars that always show (a mouse, or System Settings' "Always"), the scroller takes its width from the frame's, and a
  /// row as wide as the frame is never whole in view.
  func rebuild(offset: Int) {
    for row in rows { row.removeFromSuperview() }
    rows = (0..<40).map { Row(key: offset + $0) }
    let shown = scroll.contentSize
    for (k, row) in rows.enumerated() {
      row.frame = sideways
        ? NSRect(x: CGFloat(k) * Self.width, y: 0, width: Self.width, height: shown.height)
        : NSRect(x: 0, y: CGFloat(k) * Self.height, width: shown.width, height: Self.height)
      row.lit = row.key == hover?.current
      row.crossed = { [weak self] in self?.hover.sync() }
      document.addSubview(row)
    }
    document.frame = sideways
      ? NSRect(x: 0, y: 0, width: CGFloat(rows.count) * Self.width, height: shown.height)
      : NSRect(x: 0, y: 0, width: shown.width, height: CGFloat(rows.count) * Self.height)
    hover?.syncSoon()
  }

  func lit() -> [Int] { rows.filter(\.lit).map(\.key) }

  func wholeRows() -> [Row] {
    let clip = scroll.contentView
    let visible = clip.convert(clip.bounds, to: nil).insetBy(dx: -0.5, dy: -0.5)
    return rows.filter { visible.contains($0.convert($0.bounds, to: nil)) }
  }

  /// The row under `point` (window coordinates), inside the list's visible part.
  func under(_ point: NSPoint) -> Int? {
    let clip = scroll.contentView
    guard clip.bounds.contains(clip.convert(point, from: nil)) else { return nil }
    return rows.first { $0.bounds.contains($0.convert(point, from: nil)) }?.key
  }
}

/// Rows spread through a page (the shape of Settings' link rows): each nested in a group of its own and signed up with
/// the page's scroll view through `ScrollHoverRows`.
@MainActor
final class ScrollHoverPageProbe {
  final class Row: NSView {
    var lit = false
    private var tracking: NSTrackingArea?
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      ScrollHoverRows.attach(self) { [weak self] on in self?.lit = on }
    }
    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      // Pointer action: none — the probe's hover
      let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
      addTrackingArea(area)
      tracking = area
    }
    // Pointer action: none — the probe's hover
    override func mouseEntered(with event: NSEvent) { ScrollHoverRows.pointerCrossed(self, entered: true) { [weak self] in self?.lit = $0 } }
    // Pointer action: none — the probe's hover
    override func mouseExited(with event: NSEvent) { ScrollHoverRows.pointerCrossed(self, entered: false) { [weak self] in self?.lit = $0 } }
  }

  let scroll = NSScrollView()
  private(set) var rows: [Row] = []

  init(frame: NSRect) {
    scroll.frame = frame
    scroll.hasVerticalScroller = true
    let document = ScrollHoverProbe.Flipped()
    let h = ScrollHoverProbe.height
    // As wide as what the list shows: a scroll bar that always shows takes its width (`ScrollHoverProbe.rebuild`).
    let width = scroll.contentSize.width
    // Ten groups of four rows, each group a view of its own with a header line above its rows.
    for g in 0..<10 {
      let group = ScrollHoverProbe.Flipped(frame: NSRect(x: 0, y: CGFloat(g) * (4 * h + 20), width: width, height: 4 * h + 20))
      for k in 0..<4 {
        let row = Row(frame: NSRect(x: 0, y: 20 + CGFloat(k) * h, width: width, height: h))
        group.addSubview(row)
        rows.append(row)
      }
      document.addSubview(group)
    }
    document.frame = NSRect(x: 0, y: 0, width: width, height: 10 * (4 * h + 20))
    scroll.documentView = document
  }

  func lit() -> [Row] { rows.filter(\.lit) }

  func whole(_ row: Row) -> Bool {
    let clip = scroll.contentView
    return clip.convert(clip.bounds, to: nil).insetBy(dx: -0.5, dy: -0.5).contains(row.convert(row.bounds, to: nil))
  }
}
