import AppKit

/// A one-line label whose natural width is its cell's: the text and the label's 2 pt inset either side. The twin lays
/// labels out from that (framed 2 pt left of the text, its glyphs `width − 4` wide), as `TwinLabel(labelWithString:)`
/// measured up to macOS 26; from macOS 27 its intrinsic width is the bare text's, which cut the last letter to "…".
class TwinLabel: NSTextField {
  /// Its cell is what VoiceOver reads (`TwinLabelCell`).
  override class var cellClass: AnyClass? {
    get { TwinLabelCell.self }
    set { super.cellClass = newValue }
  }

  /// Out of the accessibility tree while it isn't drawn (faded to 0, itself or with what it's in), as SwiftUI leaves a
  /// `Text` at opacity 0 out. The cell decides for VoiceOver (`TwinLabelCell`); this answers in-process callers.
  override func isAccessibilityElement() -> Bool { super.isAccessibilityElement() && TwinAccessibility.isDrawn(self) }

  // What's set on the label goes to its cell too, the element VoiceOver reads (`TwinLabelCell`).
  override func setAccessibilityElement(_ accessibilityElement: Bool) {
    super.setAccessibilityElement(accessibilityElement)
    cell?.setAccessibilityElement(accessibilityElement)
  }
  override func setAccessibilityRole(_ accessibilityRole: NSAccessibility.Role?) {
    super.setAccessibilityRole(accessibilityRole)
    cell?.setAccessibilityRole(accessibilityRole)
  }
  override func setAccessibilityLabel(_ accessibilityLabel: String?) {
    super.setAccessibilityLabel(accessibilityLabel)
    cell?.setAccessibilityLabel(accessibilityLabel)
  }
  override func setAccessibilityIdentifier(_ accessibilityIdentifier: String?) {
    super.setAccessibilityIdentifier(accessibilityIdentifier)
    cell?.setAccessibilityIdentifier(accessibilityIdentifier)
  }
  override func setAccessibilityHelp(_ accessibilityHelp: String?) {
    super.setAccessibilityHelp(accessibilityHelp)
    cell?.setAccessibilityHelp(accessibilityHelp)
  }

  /// In a popover, vibrant, as SwiftUI's `.primary` and `.secondary` are there (measured: 57 grey against 29 on the
  /// light popover).
  override var allowsVibrancy: Bool {
    guard let window else { return false }
    return String(describing: type(of: window)).contains("Popover")
  }

  override var intrinsicContentSize: NSSize {
    // Launch tally: every TwinLabel's measuring until the first layout ends (the window's, not only the sidebar's).
    let launchTally = TwinLaunchTally.begin()
    defer { TwinLaunchTally.end("label.measure", launchTally) }
    let size = super.intrinsicContentSize
    guard let cell, size.width != NSView.noIntrinsicMetric else { return size }
    return NSSize(width: max(size.width, ceil(cell.cellSize.width)), height: size.height)
  }
}

/// A wrapping label that breaks lines as SwiftUI's `Text` does: `lineBreakStrategy` `.standard` (it includes `.pushOut`,
/// which keeps a lone word off a last line). An `NSTextField`'s default is none, which broke a word later than today's.
///
/// Not selectable unless `selectsText` says so, as SwiftUI's `Text` without `.textSelection(.enabled)`.
final class TwinWrapLabel: NSTextField {
  /// Whether a press on its words selects them. Off by default, as today's `Text`: `wrappingLabelWithString` makes a
  /// selectable field, and a press on its words started a text selection whose tracking kept the mouse-up, so the tile,
  /// card or row it sits in never got its click. Off, a press goes on to what it's in
  /// (as `TwinLabel`'s), with no I-beam and no taking the keyboard. On where today's text is selectable
  /// (`.textSelection(.enabled)`) or holds a link (a link opens only from a selectable field).
  var selectsText = false {
    didSet { super.isSelectable = selectsText || isEditable }
  }

  /// Follows `selectsText`: `isSelectable = true` alone (as `wrappingLabelWithString` sets it) leaves it unselectable. An
  /// editable one stays selectable (AppKit makes a field that isn't selectable not editable either).
  override var isSelectable: Bool {
    get { super.isSelectable }
    set { super.isSelectable = newValue && (selectsText || isEditable) }
  }

  /// Again before it's shown, in case AppKit set the cell itself.
  override func viewWillMove(toSuperview newSuperview: NSView?) {
    super.viewWillMove(toSuperview: newSuperview)
    let selects = selectsText || isEditable
    if super.isSelectable != selects { super.isSelectable = selects }
  }

  /// Its cell is what VoiceOver reads (`TwinLabelCell`).
  override class var cellClass: AnyClass? {
    get { TwinLabelCell.self }
    set { super.cellClass = newValue }
  }

  /// Out of the accessibility tree while it isn't drawn (`TwinLabel`'s).
  override func isAccessibilityElement() -> Bool { super.isAccessibilityElement() && TwinAccessibility.isDrawn(self) }

  // What's set on the label goes to its cell too (`TwinLabel`'s).
  override func setAccessibilityElement(_ accessibilityElement: Bool) {
    super.setAccessibilityElement(accessibilityElement)
    cell?.setAccessibilityElement(accessibilityElement)
  }
  override func setAccessibilityRole(_ accessibilityRole: NSAccessibility.Role?) {
    super.setAccessibilityRole(accessibilityRole)
    cell?.setAccessibilityRole(accessibilityRole)
  }
  override func setAccessibilityLabel(_ accessibilityLabel: String?) {
    super.setAccessibilityLabel(accessibilityLabel)
    cell?.setAccessibilityLabel(accessibilityLabel)
  }
  override func setAccessibilityIdentifier(_ accessibilityIdentifier: String?) {
    super.setAccessibilityIdentifier(accessibilityIdentifier)
    cell?.setAccessibilityIdentifier(accessibilityIdentifier)
  }
  override func setAccessibilityHelp(_ accessibilityHelp: String?) {
    super.setAccessibilityHelp(accessibilityHelp)
    cell?.setAccessibilityHelp(accessibilityHelp)
  }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    lineBreakStrategy = .standard
  }

  required init?(coder: NSCoder) {
    super.init(coder: coder)
    lineBreakStrategy = .standard
  }

  override var attributedStringValue: NSAttributedString {
    get { super.attributedStringValue }
    set {
      // A paragraph style of its own would override the field's strategy: give it the same.
      // An attributed string without a paragraph style breaks greedily whatever the field's strategy (task 7's
      // measure: 247 against SwiftUI's 216 at the same width): every range gets one, with the field's alignment.
      let m = NSMutableAttributedString(attributedString: newValue)
      let fieldAlignment = alignment
      m.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: m.length)) { value, range, _ in
        let copy: NSMutableParagraphStyle
        if let style = value as? NSParagraphStyle {
          guard style.lineBreakStrategy != .standard else { return }
          copy = style.mutableCopy() as! NSMutableParagraphStyle
        } else {
          copy = NSMutableParagraphStyle()
          copy.alignment = fieldAlignment
          copy.lineBreakMode = .byWordWrapping
        }
        copy.lineBreakStrategy = .standard
        m.addAttribute(.paragraphStyle, value: copy, range: range)
      }
      super.attributedStringValue = m
    }
  }
}

/// A label's element to VoiceOver. AppKit reads an NSTextField through its cell (the control is ignored, its cell stands
/// in its place), so what was set on the label alone never reached VoiceOver: the axdump md walk at 16011266d listed
/// texts set out of the tree (the applets box's lines, Clear's word, Settings' tab names, the workspace title's name) and
/// read Settings' group headings as plain texts. `TwinLabel` and `TwinWrapLabel` pass their settings on to it, and it
/// leaves the tree while its label isn't drawn, as SwiftUI leaves a `Text` at opacity 0 out.
final class TwinLabelCell: NSTextFieldCell {
  override func isAccessibilityElement() -> Bool {
    guard super.isAccessibilityElement() else { return false }
    nonisolated(unsafe) let label = controlView
    return MainActor.assumeIsolated { label.map(TwinAccessibility.isDrawn) ?? true }
  }

  /// A heading (Settings' group titles) is named by its words and has no value, as today's `AXHeading label="Basics"`:
  /// the cell answered its string as a value too (`AXHeading label="Basics" value=Basics`, axdump with the grant at
  /// 546a498b0), which VoiceOver can read twice. A plain text keeps its words as its value.
  override func accessibilityValue() -> Any? {
    accessibilityRole() == NSAccessibility.Role(rawValue: "AXHeading") ? nil : super.accessibilityValue()
  }
}
