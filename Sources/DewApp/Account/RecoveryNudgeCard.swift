import AppKit
import DewCore

/// `key.fill` "Keep your synced data safe if you lose this Mac" / [Make a recovery code] / ✕ under the pages (Account/
/// RecoveryCodePage.swift's `RecoveryNudgeCard`, in AppKit; `RecoveryCodeNudge`), on the crash note's card with its
/// parts (`CrashNoteCard`'s button and ✕): 12 pt in on every side (design rule S2); the symbol (13 pt, secondary) in a
/// 20 pt slot and 6 pt before the words (13 pt, text primary, wrapping), ✕ at the end; the button 8 pt under them,
/// trailing.
@MainActor
final class RecoveryNudgeCard: NSView {
  private let background: EmbossedCard
  private let emoji = SymbolGlyph(name: "key.fill", pointSize: 13, color: .textSecondary)
  private let words = WrapLabel(wrappingLabelWithString: "Keep your synced data safe if you lose this Mac")
  private let close = CrashNoteCard.CloseButton()
  private let make: CrashNoteCard.NoteButton

  init(app: AppState) {
    background = EmbossedCard(app: app)
    make = CrashNoteCard.NoteButton(app: app, title: "Make a recovery code", id: "sidebar.recoveryNudge.make", main: true) { [weak app] in
      app?.openRecoveryCodePage()
    }
    super.init(frame: .zero)
    wantsLayer = true
    for view in [background, emoji, words, close, make] as [NSView] { addSubview(view) }
    DewType.track(words, 13)
    words.textColor = NSColor.textPrimary
    close.action = { [weak app] in app?.recoveryNudgeNotNow() }
    close.setAccessibilityLabel("Not now")
    close.setAccessibilityIdentifier("sidebar.recoveryNudge.close")
    ViewAnchors.tag(close, "sidebar.recoveryNudge.close")
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityIdentifier("sidebar.recoveryNudge")
    ViewAnchors.tag(self, "sidebar.recoveryNudge")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  func height(for width: CGFloat) -> CGFloat { layout(width: width, apply: false) }

  override func layout() {
    super.layout()
    background.frame = bounds
    _ = layout(width: bounds.width, apply: true)
  }

  @discardableResult
  private func layout(width: CGFloat, apply: Bool) -> CGFloat {
    let inner = CGRect(x: 12, y: 12, width: max(0, width - 24), height: 0)
    let lead = inner.minX + 20 + 6
    let room = max(0, inner.maxX - 18 - 4 - lead)
    let ws = words.sizeThatFits(NSSize(width: room, height: .greatestFiniteMagnitude))
    let y = inner.minY
    if apply {
      emoji.frame = CGRect(x: inner.minX, y: y, width: 20, height: 16)
      words.frame = CGRect(x: lead - 2, y: y, width: room + 2, height: ceil(ws.height))
      close.frame = CGRect(x: inner.maxX - 18, y: y, width: 18, height: 18)
    }
    let buttonY = y + max(ceil(ws.height), 18) + 8
    let bw = make.fittingSize.width
    if apply { make.frame = CGRect(x: inner.maxX - bw, y: buttonY, width: bw, height: 24) }
    return buttonY + 24 + 12
  }
}
