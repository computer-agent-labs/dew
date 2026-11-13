import AppKit
import DewCore

/// `SettingsButton` by hand, for rows the kit doesn't make (13 pt, 4 pt either side of it, `.simple(…, slim: true)`: the
/// colour at 30 %, 20 % hovered), as the kit's `.button` control.
@MainActor
enum TwinSettingsButton {
  static func make(app: AppState, title: String, prominent: Bool = false, id: String? = nil, action: @escaping () -> Void) -> TwinStandardButton {
    let button = TwinStandardButton()
    let label = TwinLabel(labelWithString: title)
    label.font = TwinSettings.titleFont
    button.content.addSubview(label)
    let color: NSColor = prominent ? app.palette.accent : .secondaryLabelColor
    button.color = color.opacity(0.3)
    button.hoveredColor = color.opacity(0.2)
    button.action = action
    button.setAccessibilityLabel(title)
    let identifier = "preferences.button.\(id ?? title)"
    button.setAccessibilityIdentifier(identifier)
    E2EViewFramesTwin.tag(button, identifier)
    return button
  }

  static func size(_ button: TwinStandardButton) -> CGSize {
    guard let label = button.content.subviews.first as? NSTextField else { return .zero }
    let s = label.intrinsicContentSize
    return CGSize(width: s.width - 4 + 8 + 20, height: s.height + 4)
  }

  /// Sized and placed at `origin`, its words centred.
  static func place(_ button: TwinStandardButton, at origin: CGPoint) {
    let s = size(button)
    button.frame = CGRect(origin: origin, size: s)
    if let label = button.content.subviews.first as? NSTextField {
      let ls = label.intrinsicContentSize
      label.frame = CGRect(x: (s.width - ls.width) / 2, y: (s.height - ls.height) / 2, width: ls.width, height: ls.height)
    }
  }
}
