import AppKit
import DewCore

/// What SwiftUI leaves out of the accessibility tree that an AppKit view keeps: a control that isn't drawn. SwiftUI
/// drops a view at opacity 0 (the page rows' hover buttons, a faded-out top bar button); AppKit only drops hidden ones,
/// so the twin's tree had 594 nodes against today's 216 (accessibility dumps, 14 Nov).
@MainActor
enum TwinAccessibility {
  /// Drawn: not hidden, and neither it nor its layer faded out, nor any view it's in (SwiftUI drops what's under an
  /// opacity 0 too: a faded-out card's buttons and texts).
  static func isDrawn(_ view: NSView) -> Bool {
    guard !view.isHiddenOrHasHiddenAncestor else { return false }
    var next: NSView? = view
    while let current = next {
      if current.alphaValue <= 0.01 || (current.layer?.opacity ?? 1) <= 0.01 { return false }
      next = current.superview
    }
    return true
  }

  /// VoiceOver's "show menu" (AXShowMenu) on an element whose context menu `host` builds (`menu(for:)`): the menu pops up
  /// on the element as a right-click there would. SwiftUI's `.contextMenu` gives every element under it the action
  /// (today's page, folder and divider rows, workspace tiles and title, and each part of the title pill). The menu is
  /// built now, so an element with none (the title pill without a page, the title without a shown workspace) answers
  /// false; it opens after the accessibility call has returned: the menu's tracking runs until it closes.
  static func showContextMenu(of host: NSView, at element: NSView? = nil) -> Bool {
    let view = element ?? host
    guard let window = view.window,
          let event = NSEvent.mouseEvent(with: .rightMouseDown, location: view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil),
                                         modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1),
          let menu = host.menu(for: event) else { return false }
    DispatchQueue.main.async { [weak view] in
      guard let view, view.window != nil else { return }
      NSMenu.popUpContextMenu(menu, with: event, for: view)
    }
    return true
  }

  /// `children` without the texts of a SwiftUI `Button`'s label (an ignored view stands for its own children), for a
  /// view that is a button to VoiceOver: today's `Button` reads them as its name, not as texts of their own. An editable
  /// field stays.
  static func withoutTexts(_ children: [Any]) -> [Any] {
    children.flatMap { child -> [Any] in
      if let field = view(of: child) as? NSTextField, !field.isEditable { return [] }
      if let cell = child as? NSCell, !cell.isAccessibilityElement() { return [] }
      if let view = child as? NSView, !view.isAccessibilityElement() { return withoutTexts(view.accessibilityChildren() ?? []) }
      return [child]
    }
  }

  /// The view a child in an `accessibilityChildren()` list stands for: itself, or a cell's control. AppKit reads an
  /// NSControl (an NSTextField, NSPopUpButton, NSButton) through its cell, so a list holds the label's cell, not the
  /// label (axdump md walk at 16011266d: the texts a button folded by the field's identity were still its children, and
  /// the title's cell sorted last in the top bar).
  static func view(of child: Any) -> NSView? {
    if let view = child as? NSView { return view }
    if let cell = child as? NSCell { return cell.controlView }
    return nil
  }

  /// `child` is `view` or `view`'s cell.
  static func stands(_ child: Any, for view: NSView) -> Bool { Self.view(of: child) === view }

  /// An accessibility id on `view` and, for a control, on its cell too (the cell is what VoiceOver and the md walk read:
  /// a popup's id and name set on the button alone never reached it).
  static func setIdentifier(_ identifier: String?, on view: NSView) {
    view.setAccessibilityIdentifier(identifier)
    (view as? NSControl)?.cell?.setAccessibilityIdentifier(identifier)
  }

  /// A container's accessibility id as today's SwiftUI hands it out: an `.accessibilityIdentifier` on a view that isn't
  /// an element goes to each element inside it, over their own ids (the toast stack's `content.toastStack`); the nearest
  /// ones only, so a scroll area or a group takes it, not what's in it. On a plain view that isn't an element either,
  /// the id was in no accessibility tree. For a container's `accessibilityChildren()`: `children` are its own
  /// (`super.accessibilityChildren()`), handed back flattened as `unignored` with `identifier` on each; with no
  /// identifier (an empty one, as `accessibilityIdentifier()` reads unset), as they are.
  static func identified(_ identifier: String, _ children: [Any]) -> [Any] {
    guard !identifier.isEmpty else { return children }
    let elements = unignored(children)
    for element in elements {
      if let view = element as? NSView {
        write(identifier, on: view)
        if let cell = (view as? NSControl)?.cell { write(identifier, on: cell) }
      } else if let cell = element as? NSCell {
        write(identifier, on: cell)
        if let control = cell.controlView { write(identifier, on: control) }
      } else if let element = element as? NSAccessibilityElement {
        write(identifier, on: element)
      }
    }
    return elements
  }

  /// `identifier` on a view, a cell or an element the twin made. Written whatever it was: reading an element's id while
  /// the accessibility server gathers a container's children failed the whole window's children (AXChildren -25205: the
  /// twin's main window read 14 elements for 56; axids, 26 Nov, when it was written only where it differed).
  static func write(_ identifier: String, on object: AnyObject) {
    switch object {
    case let view as NSView: view.setAccessibilityIdentifier(identifier)
    case let cell as NSCell: cell.setAccessibilityIdentifier(identifier)
    case let element as NSAccessibilityElement: element.setAccessibilityIdentifier(identifier)
    default: break
    }
  }

  /// The ids `identified` wrote over on a container's elements, put back as each leaves it (`restore`): for a container
  /// whose elements are someone else's for a while (the HTML fullscreen window's page view, back in its pane after).
  /// Their own ids are read by `keep`, outside an accessibility request (see `write`); one never read goes back unset.
  @MainActor
  final class HandedIDs {
    private struct Kept {
      weak var object: AnyObject?
      var id: String
    }

    /// Ids as `keep` last read them, and the elements handed the container's with what each goes back to.
    private var known: [ObjectIdentifier: Kept] = [:]
    private var handed: [ObjectIdentifier: Kept] = [:]

    /// Reads the ids of `view` and everything in it (and their cells) as they are now: call from layout, never from
    /// `accessibilityChildren()`. One already handed the container's id keeps what was read before.
    func keep(_ view: NSView) {
      func note(_ object: AnyObject, _ id: String) {
        let key = ObjectIdentifier(object)
        guard handed[key]?.object !== object else { return }
        known[key] = Kept(object: object, id: id)
      }
      func visit(_ view: NSView) {
        note(view, view.accessibilityIdentifier())
        if let cell = (view as? NSControl)?.cell { note(cell, cell.accessibilityIdentifier()) }
        view.subviews.forEach(visit)
      }
      visit(view)
      known = known.filter { $0.value.object != nil }
    }

    /// `identified(identifier, children)` for `container`, remembering what each element goes back to; those no longer
    /// in `container` get theirs back first. Reads no element's id.
    func identified(_ identifier: String, _ children: [Any], in container: NSView) -> [Any] {
      restore { !TwinAccessibility.isIn($0, container) }
      guard !identifier.isEmpty else { return children }
      let elements = TwinAccessibility.unignored(children)
      func note(_ object: AnyObject) {
        let key = ObjectIdentifier(object)
        guard handed[key]?.object !== object else { return }
        let own = known[key].flatMap { $0.object === object ? $0.id : nil } ?? ""
        handed[key] = Kept(object: object, id: own)
      }
      for element in elements {
        let object = element as AnyObject
        note(object)
        if let cell = (object as? NSControl)?.cell { note(cell) } else if let control = (object as? NSCell)?.controlView { note(control) }
      }
      return TwinAccessibility.identified(identifier, elements)
    }

    /// Each handed element `leaving` says has left (every one by default) gets its own id back.
    func restore(where leaving: (AnyObject) -> Bool = { _ in true }) {
      for (key, kept) in handed {
        guard let object = kept.object else { handed[key] = nil; continue }
        guard leaving(object) else { continue }
        TwinAccessibility.write(kept.id, on: object)
        handed[key] = nil
      }
    }
  }

  /// An accessibility name on `view` and, for a control, on its cell too (`setIdentifier`'s).
  static func setLabel(_ label: String?, on view: NSView) {
    view.setAccessibilityLabel(label)
    (view as? NSControl)?.cell?.setAccessibilityLabel(label)
  }

  /// The words a button's label shows, in order: its drawn, not editable texts under `view`.
  static func texts(in view: NSView) -> [String] {
    view.subviews.flatMap { sub -> [String] in
      guard isDrawn(sub) else { return [] }
      if let field = sub as? NSTextField, !field.isEditable { return field.stringValue.isEmpty ? [] : [field.stringValue] }
      return texts(in: sub)
    }
  }

  /// An icon as today's `IconGlyph` is to VoiceOver, for a view that draws it in a layer: an SF Symbol an image named as
  /// the symbol, its id the symbol's name (SwiftUI's `Image(systemName:)`: `magnifyingglass`, "Search"); an emoji or a
  /// letter a text; one of Dew's own symbols an image with its name as id; a favicon or a picture an unnamed image;
  /// keycaps none. `frame` is in `parent`'s coordinates; the element is made once per icon (`reuse` when it's the same).
  /// `namesUnnamed`: a symbol with no description, or one of Dew's own, is named by its name, as SwiftUI's `Image` reads
  /// in today's tree ("pip", "arrow.up.forward.app.fill", "dew.sparkle.filled": axids, 26 Nov).
  static func iconElement(_ icon: IconSpec, parent: NSView, frame: CGRect, reuse: NSAccessibilityElement?,
                          namesUnnamed: Bool = false) -> NSAccessibilityElement? {
    let element: NSAccessibilityElement
    if let reuse { element = reuse } else {
      element = TwinViewRectElement()
      switch icon {
      case .symbol(let name):
        let symbol = TwinSymbols.spokenName(name)
        if symbol.isSymbol {
          element.setAccessibilityRole(.image)
          element.setAccessibilityLabel(symbol.name ?? (namesUnnamed ? name : nil))
          element.setAccessibilityIdentifier(name)
        } else {
          element.setAccessibilityRole(.staticText)
          element.setAccessibilityValue(name)
        }
      case .custom(let name):
        element.setAccessibilityRole(.image)
        if namesUnnamed { element.setAccessibilityLabel(name) }
        element.setAccessibilityIdentifier(name)
      case .asset, .favicon, .image:
        element.setAccessibilityRole(.image)
      case .shortcuts, .workspaceGlyph:   // (a workspace's glyph is decor, hidden as SwiftUI's `IconGlyph` hides it)
        return nil
      }
    }
    element.setAccessibilityParent(parent)
    element.setAccessibilityFrameInParentSpace(frame)
    (element as? TwinViewRectElement)?.rectInParent = frame
    return element
  }

  /// `children` as the server gathers them: a view that isn't an element stands for its own children (in order).
  static func unignored(_ children: [Any]) -> [Any] {
    children.flatMap { child -> [Any] in
      if let view = child as? NSView, !view.isAccessibilityElement() { return unignored(view.accessibilityChildren() ?? []) }
      if let cell = child as? NSCell, !cell.isAccessibilityElement() { return [] }
      return [child]
    }
  }

  /// `children` (flattened as `unignored`) in the order of `rank` (lowest first), the same rank in their own order: the
  /// order today's SwiftUI declares where the twin's views stack in another.
  static func ordered(_ children: [Any], by rank: (Any) -> Int) -> [Any] {
    unignored(children).enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
  }

  /// `child` (a view, or a control's cell) is `container` or inside it.
  static func isIn(_ child: Any, _ container: NSView) -> Bool {
    // An element the twin made (an icon, `TwinViewRectElement`) is in its parent view.
    if let element = child as? NSAccessibilityElement, let parent = element.accessibilityParent() { return isIn(parent, container) }
    guard let view = Self.view(of: child) else { return false }
    return view === container || view.isDescendant(of: container)
  }
}

/// An element framed by a rect in its parent view's own coordinates, flipped or not.
/// `setAccessibilityFrameInParentSpace` takes its rect from the parent's bottom edge, whatever the parent's
/// `isFlipped`: in a flipped view a rect off the middle lands mirrored (Lazy Search's magnifier 141 pt low, over the
/// results, and moving with the list's height). This one converts its rect through the parent view and its window each
/// time it's asked, so it follows the window too. A row's glyphs, centred top to bottom, came out the same either way.
/// Every element the twin makes is enabled (`isAccessibilityEnabled`; `setAccessibilityEnabled(true)` on a plain
/// NSAccessibilityElement), or VoiceOver says "dimmed" on it.
final class TwinViewRectElement: NSAccessibilityElement {
  /// The rect in the parent view's coordinates (its `isFlipped` respected).
  var rectInParent: CGRect = .zero

  /// Enabled, as today's SwiftUI image or text is: an NSAccessibilityElement answers AXEnabled false by default, so
  /// VoiceOver read Lazy Search's magnifier, row glyphs, 🏠 and chevron "dimmed" (axdump with the grant, 546a498b0: the
  /// only `disabled` nodes in the twin's ax-* walk, none in today's).
  override func isAccessibilityEnabled() -> Bool { true }

  override func accessibilityFrame() -> NSRect {
    // Only the parent view and the rect go into the main-actor part (a view is Sendable; the element isn't).
    let rect = rectInParent
    guard let parent = accessibilityParent() as? NSView else { return super.accessibilityFrame() }
    let frame: NSRect? = MainActor.assumeIsolated {
      guard let window = parent.window else { return nil }
      return window.convertToScreen(parent.convert(rect, to: nil))
    }
    return frame ?? super.accessibilityFrame()
  }
}

/// A plain view that hands its accessibility id to the elements inside it (`TwinAccessibility.identified`), as today's
/// SwiftUI container with `.accessibilityIdentifier` does: for a container the twin builds from a bare view.
final class TwinIdentifiedView: NSView {
  /// The id each element inside it carries.
  let handedID: String
  private let flipsLayout: Bool

  init(_ handedID: String, flipped: Bool = true) {
    self.handedID = handedID
    self.flipsLayout = flipped
    super.init(frame: .zero)
    setAccessibilityIdentifier(handedID)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { flipsLayout }
  override func accessibilityChildren() -> [Any]? { TwinAccessibility.identified(handedID, super.accessibilityChildren() ?? []) }
}
