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
      if let field = child as? NSTextField, !field.isEditable { return [] }
      if let view = child as? NSView, !view.isAccessibilityElement() { return withoutTexts(view.accessibilityChildren() ?? []) }
      return [child]
    }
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
  static func iconElement(_ icon: IconSpec, parent: NSView, frame: CGRect, reuse: NSAccessibilityElement?) -> NSAccessibilityElement? {
    let element: NSAccessibilityElement
    if let reuse { element = reuse } else {
      element = NSAccessibilityElement()
      switch icon {
      case .symbol(let name):
        let symbol = TwinSymbols.spokenName(name)
        if symbol.isSymbol {
          element.setAccessibilityRole(.image)
          element.setAccessibilityLabel(symbol.name)
          element.setAccessibilityIdentifier(name)
        } else {
          element.setAccessibilityRole(.staticText)
          element.setAccessibilityValue(name)
        }
      case .custom(let name):
        element.setAccessibilityRole(.image)
        element.setAccessibilityIdentifier(name)
      case .asset, .favicon, .image:
        element.setAccessibilityRole(.image)
      case .shortcuts:
        return nil
      }
    }
    element.setAccessibilityParent(parent)
    element.setAccessibilityFrameInParentSpace(frame)
    return element
  }

  /// `children` as the server gathers them: a view that isn't an element stands for its own children (in order).
  static func unignored(_ children: [Any]) -> [Any] {
    children.flatMap { child -> [Any] in
      if let view = child as? NSView, !view.isAccessibilityElement() { return unignored(view.accessibilityChildren() ?? []) }
      return [child]
    }
  }

  /// `children` (flattened as `unignored`) in the order of `rank` (lowest first), the same rank in their own order: the
  /// order today's SwiftUI declares where the twin's views stack in another.
  static func ordered(_ children: [Any], by rank: (Any) -> Int) -> [Any] {
    unignored(children).enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
  }

  /// `view` is `container` or inside it.
  static func isIn(_ view: Any, _ container: NSView) -> Bool {
    guard let view = view as? NSView else { return false }
    return view === container || view.isDescendant(of: container)
  }
}
