import AppKit
import DewCore

/// Selectable, non-editable text with clickable links (SwiftUI's `Text` with `.textSelection(.enabled)`): an
/// `NSTextView` sized to its text.
@MainActor
final class TwinSelectableText: NSTextView, NSTextViewDelegate {
  /// The size of its text where none is set (a chat's answers).
  static let chatFontSize: CGFloat = 14

  private let openLink: (URL) -> Void

  init(_ text: NSAttributedString, openLink: @escaping (URL) -> Void) {
    self.openLink = openLink
    let storage = NSTextStorage(attributedString: text)
    let layout = NSLayoutManager()
    storage.addLayoutManager(layout)
    let container = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
    container.lineFragmentPadding = 0
    container.widthTracksTextView = true
    layout.addTextContainer(container)
    super.init(frame: .zero, textContainer: container)
    isEditable = false
    isSelectable = true
    drawsBackground = false
    textContainerInset = .zero
    isVerticallyResizable = false
    isHorizontallyResizable = false
    linkTextAttributes = [.cursor: NSCursor.pointingHand]
    delegate = self
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override init(frame frameRect: NSRect, textContainer container: NSTextContainer?) {
    openLink = { _ in }
    super.init(frame: frameRect, textContainer: container)
  }

  func height(width: CGFloat) -> CGFloat {
    guard let container = textContainer, let layout = layoutManager else { return 0 }
    container.size = NSSize(width: max(1, width), height: .greatestFiniteMagnitude)
    layout.ensureLayout(for: container)
    return ceil(layout.usedRect(for: container).height)
  }

  /// The first line's baseline, from the top.
  var firstBaseline: CGFloat {
    guard let layout = layoutManager, let storage = textStorage, storage.length > 0 else { return 0 }
    let font = storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont ?? .systemFont(ofSize: TwinSelectableText.chatFontSize)
    let rect = layout.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
    return rect.minY + font.ascender
  }

  func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
    if let url = link as? URL { openLink(url) } else if let s = link as? String, let url = URL(string: s) { openLink(url) }
    return true
  }
}
