#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

// The hover guard test's popover content in AppKit (UIPopoverHoverTests+SwiftUI.swift's `HoverGuardTestPopover`): a
// search field that takes the keyboard as it shows, then `HoverGuardTest.rows` rows, each 32 pt and 2 apart, lit (the
// primary at 10 %) while the pointer is on it, 8 pt in, 260 pt wide. E2E only.

extension HoverGuardTest {
  @MainActor static func makeController() -> NSViewController {
    let controller = NSViewController()
    controller.view = TwinHoverGuardTestView()
    return controller
  }
}

@MainActor
private final class TwinHoverGuardTestView: NSView {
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
      E2EViewFramesTwin.tag(self, "hoverGuardTest.row.\(index)")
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
