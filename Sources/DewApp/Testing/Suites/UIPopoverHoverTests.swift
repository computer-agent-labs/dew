
#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Hover in a window over a browser window while a view in it holds the browser window's first responder. Browser
/// windows take mouse moves (`EdgeReveal`), and AppKit sends them to the first responder in that
/// window's coordinates; a view there read them as its own window's, so hover landed off by the windows' offset.
/// `MainWindow.sendEvent` keeps them from it.
extension UISuites {
  func addPopoverHoverTests(_ s: E2ESuite) {
    let shell: Set<E2ERequirement> = [.shellDriver, .fixtures]

    // The condition on purpose: Dew's popovers don't lend their first responder (DewPopover's panels), but an AppKit
    // popover does, as the mini-window workspace list's still is. It failed without the guard.
    s.test("popover hover: a view in another window holding the browser window's first responder doesn't misplace hover",
           requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      _ = try await ctx.workspace(d, "Hover guard", tree: [("g1", [])])
      await ctx.sleep(0.4)
      let content = try ctx.unwrap(w.contentView, "the window's content")
      await E2EInput.hover(to: NSPoint(x: content.bounds.maxX - 60, y: content.bounds.midY), in: w)
      let popover = NSPopover()
      popover.behavior = .applicationDefined
      popover.animates = false
      popover.contentViewController = HoverGuardTest.makeController()
      // Over the page, away from the window's bottom-left corner, so the popover's window is well off the browser
      // window's origin (the misplaced hover's offset).
      popover.show(relativeTo: NSRect(x: content.bounds.midX, y: content.bounds.midY, width: 1, height: 1), of: content,
                   preferredEdge: .maxX)
      ctx.onCleanup { popover.close() }
      let pw = try ctx.unwrap(popover.contentViewController?.view.window, "the popover's window")
      try await ctx.waitUntil("a view in the popover is the browser window's first responder", timeout: 3) {
        (w.firstResponder as? NSView)?.window === pw
      }
      let lit = { E2EViewFrames.ids(prefix: "hoverGuardTest.lit.", in: pw) }
      for row in 0..<HoverGuardTest.rows {
        let frame = try ctx.unwrap(E2EViewFrames.frame("hoverGuardTest.row.\(row)", in: pw), "row \(row)")
        await E2EInput.hover(to: NSPoint(x: frame.midX, y: frame.midY), in: pw)
        try await ctx.waitUntil("the pointer on row \(row) lights it alone, lit: \(lit())", timeout: 2) {
          lit() == ["hoverGuardTest.lit.\(row)"]
        }
      }
      popover.close()
    }

    s.test("popover hover: the folder icon picker lights the icon under the pointer while its search has the keyboard",
           requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Hover folder icon", tree: [("f1", [])])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "the workspace")
      await ctx.sleep(0.4)
      app.commandSystem?.env.run(.newFolder)
      try await ctx.waitUntil("a folder", timeout: 3) { !workspace.folders.isEmpty }
      app.sidebar.renamingFolderItemID = nil
      await ctx.sleep(0.4)
      let folder = try ctx.unwrap(workspace.folders.first, "the folder")
      ctx.onCleanup { app.sidebar.iconPickerItemID = nil }
      // The pointer on the page, away from where the picker opens; its search field takes the keyboard as it shows.
      await E2EInput.hover(to: NSPoint(x: w.frame.width - 60, y: 80), in: w)
      app.sidebar.iconPickerItemID = folder.id
      var found: NSWindow?
      try await ctx.waitUntil("the folder's icon picker shows", timeout: 4) {
        found = NSApp.windows.first { $0 !== w && $0.isVisible && !E2EViewFrames.ids(prefix: "workspaceSettings.iconCell.", in: $0).isEmpty }
        return found != nil
      }
      await ctx.sleep(0.5)
      let pw = try ctx.unwrap(found, "the picker's window")
      let cells = E2EViewFrames.ids(prefix: "workspaceSettings.iconCell.", in: pw)
        .compactMap { id in E2EViewFrames.visibleFrame(id, in: pw).map { (id, $0) } }
        .filter { $0.1.width > 30 && $0.1.height > 30 }
        .sorted { ($0.1.maxY, -$0.1.minX) > ($1.1.maxY, -$1.1.minX) }
      try ctx.require(cells.count >= 12, "the picker shows icon cells", "\(cells.count)")
      let lit = { E2EViewFrames.ids(prefix: "iconCell.hovered.", in: pw).map { String($0.dropFirst("iconCell.hovered.".count)) } }
      // The first cell, one in the middle, the last one shown: that one alone lit.
      for (id, cell) in [cells[0], cells[cells.count / 2], cells[cells.count - 1]] {
        let value = String(id.dropFirst("workspaceSettings.iconCell.".count))
        await E2EInput.hover(to: NSPoint(x: cell.midX, y: cell.midY), in: pw)
        try await ctx.waitUntil("the pointer on \(value) lights it alone, lit: \(lit())", timeout: 2) { lit() == [value] }
      }
      app.sidebar.iconPickerItemID = nil
    }
  }
}

/// E2E only: the hover guard test's popover content (a search field that takes the keyboard, rows that light on hover;
/// `hoverGuardTest.row.<n>`, `hoverGuardTest.lit.<n>`).
enum HoverGuardTest {
  static let rows = 5
}

#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

// The hover guard test's popover content: a search field that takes the keyboard as it shows, then
// `HoverGuardTest.rows` rows, each 32 pt and 2 apart, lit (the primary at 10 %) while the pointer is on it, 8 pt in,
// 260 pt wide. E2E only.

extension HoverGuardTest {
  @MainActor static func makeController() -> NSViewController {
    let controller = NSViewController()
    controller.view = HoverGuardTestView()
    return controller
  }
}

@MainActor
private final class HoverGuardTestView: NSView {
  private let field = NSTextField()
  private var rows: [Row] = []

  /// A row: "Row n", centred; lit while the pointer's on it, with its `hoverGuardTest.lit.<n>` probe there only then.
  final class Row: NSView {
    let index: Int
    private let label: NSTextField
    private var probe: Probe?
    private var tracking: NSTrackingArea?
    var lit = false {
      didSet {
        guard lit != oldValue else { return }
        layer?.backgroundColor = lit ? NSColor.labelColor.withAlphaComponent(0.1).cgColor(in: effectiveAppearance) : nil
        if lit {
          let p = Probe(id: "hoverGuardTest.lit.\(index)")
          p.frame = bounds
          addSubview(p)
          probe = p
        } else {
          probe?.removeFromSuperview()
          probe = nil
        }
      }
    }
    var onHover: ((Int, Bool) -> Void)?

    init(index: Int) {
      self.index = index
      label = NSTextField(labelWithString: "Row \(index)")
      super.init(frame: .zero)
      wantsLayer = true
      label.alignment = .center
      addSubview(label)
      ViewAnchors.tag(self, "hoverGuardTest.row.\(index)")
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    override func layout() {
      super.layout()
      let s = label.intrinsicContentSize
      label.frame = CGRect(x: 0, y: (bounds.height - s.height) / 2, width: bounds.width, height: s.height)
      probe?.frame = bounds
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      // Pointer action: none — test-only hover look
      let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
      addTrackingArea(area)
      tracking = area
    }
    // Pointer action: none — test-only hover look
    override func mouseEntered(with event: NSEvent) { onHover?(index, true) }
    // Pointer action: none — test-only hover look
    override func mouseExited(with event: NSEvent) { onHover?(index, false) }
  }

  /// An E2E frame probe registered while it's in a window (`.e2eFrame` on a `Color.clear`).
  final class Probe: NSView {
    let id: String
    init(id: String) {
      self.id = id
      super.init(frame: .zero)
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if window != nil { E2EViewFrames.register(self, id: id) } else { E2EViewFrames.unregister(self, id: id) }
    }
    override func removeFromSuperview() {
      E2EViewFrames.unregister(self, id: id)
      super.removeFromSuperview()
    }
  }

  init() {
    let fieldHeight: CGFloat = 22
    let height = 8 + fieldHeight + CGFloat(HoverGuardTest.rows) * (2 + 32) + 8
    super.init(frame: CGRect(x: 0, y: 0, width: 260, height: height))
    field.placeholderString = "Search"
    field.bezelStyle = .roundedBezel
    addSubview(field)
    for i in 0..<HoverGuardTest.rows {
      let row = Row(index: i)
      row.onHover = { [weak self] index, inside in self?.hover(index, inside) }
      rows.append(row)
      addSubview(row)
    }
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }
  override var isFlipped: Bool { true }

  /// `onHover { inside in if inside { lit = row } else if lit == row { lit = nil } }`: one row lit at a time.
  private func hover(_ index: Int, _ inside: Bool) {
    for row in rows {
      if inside { row.lit = row.index == index } else if row.index == index { row.lit = false }
    }
  }

  override func layout() {
    super.layout()
    let width = bounds.width - 16
    field.frame = CGRect(x: 8, y: 8, width: width, height: 22)
    var y = field.frame.maxY
    for row in rows {
      y += 2
      row.frame = CGRect(x: 8, y: y, width: width, height: 32)
      y += 32
    }
  }

  // `.onAppear { DispatchQueue.main.async { fieldFocused = true } }`.
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    guard window != nil else { return }
    DispatchQueue.main.async { [weak self] in
      guard let self, let window = self.window else { return }
      window.makeFirstResponder(self.field)
    }
  }
}
