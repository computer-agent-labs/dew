import AppKit
import DewCore

/// A profile's badge: its initial on its colour, in a circle (an avatar's shape, design rule R4), the letter 0.55 of the
/// size, semibold rounded, white or dark as reads on the colour: the recipe the workspace's Profile picker (16 pt,
/// `WorkspaceSettings.ProfileButton`) and Settings › Profiles (26 pt) draw. A page row on a profile other than its
/// workspace's shows it at 14 pt (Settings › Advanced › Experimental "Per-page profiles", `TabRow`), with "In <profile>"
/// as its tooltip and VoiceOver label.
@MainActor
final class ProfileBadge: NSView {
  private let circle = StillLayer()
  private let initial = Label(labelWithString: "")
  private let size: CGFloat
  private var shownProfile: BrowserProfile?
  private var shownAppearance: NSAppearance?
  private var tracking: NSTrackingArea?
  private var hovering = false
  /// The pointer came onto it or left: a row's badge is one of its buttons for the page's hover card, which keeps away
  /// while the badge's tooltip has that place (`TabRow.pageButtonHovered`).
  var onHover: ((Bool) -> Void)?

  init(size: CGFloat) {
    self.size = size
    super.init(frame: CGRect(x: 0, y: 0, width: size, height: size))
    wantsLayer = true
    circle.cornerRadius = size / 2
    layer?.addSublayer(circle)
    initial.font = NSFont(descriptor: NSFont.systemFont(ofSize: size * 0.55, weight: .semibold).fontDescriptor.withDesign(.rounded)!,
                          size: size * 0.55)
    initial.alignment = .center
    addSubview(initial)
    setAccessibilityElement(true)
    setAccessibilityRole(.image)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override var intrinsicContentSize: NSSize { NSSize(width: size, height: size) }

  /// What the tooltip and VoiceOver say: "In Work".
  static func label(_ profile: BrowserProfile) -> String { "In \(profile.name)" }

  func show(_ profile: BrowserProfile, appearance: NSAppearance) {
    guard profile != shownProfile || appearance.name != shownAppearance?.name else { return }
    shownProfile = profile
    shownAppearance = appearance
    let color = WorkspaceSettings.ProfileButton.color(profile.color)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    circle.backgroundColor = color.cgColor(in: appearance)
    CATransaction.commit()
    initial.stringValue = profile.initial
    initial.textColor = NSColor.white.readable(on: color)
    setAccessibilityLabel(Self.label(profile))
    needsLayout = true
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    // Pointer action: none — tells the row its hover card stays away
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
    addTrackingArea(area)
    tracking = area
  }

  private func setHover(_ on: Bool) {
    guard on != hovering else { return }
    hovering = on
    onHover?(on)
  }

  // Pointer action: none — tells the row its hover card stays away
  override func mouseEntered(with event: NSEvent) { setHover(true) }
  // Pointer action: none — tells the row its hover card stays away
  override func mouseExited(with event: NSEvent) { setHover(false) }
  override func viewDidHide() {
    super.viewDidHide()
    setHover(false)
  }

  override func layout() {
    super.layout()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    circle.frame = CGRect(x: (bounds.width - size) / 2, y: (bounds.height - size) / 2, width: size, height: size)
    CATransaction.commit()
    let iss = initial.intrinsicContentSize
    initial.frame = CGRect(x: circle.frame.midX - iss.width / 2, y: circle.frame.midY - iss.height / 2, width: iss.width, height: iss.height)
  }
}
