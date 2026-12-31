import AppKit
import DewCore

/// Length and Symbols, unfolded with a strong password's row in the list under a new-password box
/// (`PasswordsController.StrongControls`): a hairline 6 pt from that row, clear of its key's shadow, then 6 pt on, two
/// 32 pt rows (over the row in a list above its box: the rows, then the hairline), their words on the rows' icon's line.
/// The slider is neutral (design rule C2: the accent is the switch's), with a tick at the default length. Nothing here
/// takes the keyboard from the page.
// Design exception K5: they unfold in the list, not in a ⌄ list: a length is a slider's, and each change shows in the
// password beside them, which a menu would cover (approved 2026-12-31)
// Design exception M9: no key opens or changes them: the highlight stays on a password, so ⏎ is always clear (approved
// 2026-12-31)
@MainActor
final class StrongPasswordControls: NSView {
  private static var rowHeight: CGFloat { DewType.height(32, lines: 1) }
  static var height: CGFloat { 6 + 1 + 6 + 2 * rowHeight }

  private let app: AppState
  var isAbove = false { didSet { if isAbove != oldValue { needsLayout = true } } }
  /// The person's slider or switch. The caller shows what came of it.
  var setLength: ((Int) -> Void)?
  var setSymbols: ((Bool) -> Void)?
  let slider = LengthSlider()
  let toggle = SettingsSwitch()
  private let lengthTitle = Label(labelWithString: "Length")
  private let value = Label(labelWithString: "")
  private let symbolsTitle = Label(labelWithString: "Symbols")
  private let reason = Label(labelWithString: "")
  private let divider = StillLayer()
  private let tick = StillLayer()
  private(set) var shown: PasswordsController.StrongControls?

  init(app: AppState) {
    self.app = app
    super.init(frame: .zero)
    wantsLayer = true
    layer?.addSublayer(divider)
    layer?.addSublayer(tick)
    tick.cornerRadius = 1
    for (label, size, weight) in [(lengthTitle, CGFloat(13), NSFont.Weight.regular), (value, 13, .medium), (symbolsTitle, 13, .regular), (reason, 11, .regular)] {
      DewType.track(label, size, weight: weight)
      // The slider and the switch say them.
      label.setAccessibilityElement(false)
      addSubview(label)
    }
    slider.isContinuous = true
    slider.controlSize = .small
    slider.refusesFirstResponder = true
    slider.setAccessibilityLabel("Length")
    slider.target = self
    slider.action = #selector(slid)
    addSubview(slider)
    toggle.controlSize = .small
    toggle.refusesFirstResponder = true
    toggle.setAccessibilityLabel("Symbols")
    toggle.target = self
    toggle.action = #selector(switched)
    addSubview(toggle)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  func show(_ controls: PasswordsController.StrongControls) {
    // Always put back, even when nothing changed: a length or a switch the site turned down.
    slider.minValue = Double(controls.lengths.lowerBound)
    slider.maxValue = Double(max(controls.lengths.upperBound, controls.lengths.lowerBound + 1))
    if Int(slider.doubleValue.rounded()) != controls.length { slider.doubleValue = Double(controls.length) }
    let state: NSControl.StateValue = controls.symbols ? .on : .off
    if toggle.state != state { toggle.state = state }
    guard controls != shown else { return }
    let before = shown
    shown = controls
    slider.isEnabled = controls.lengths.count > 1
    toggle.isEnabled = controls.symbolsRule == .free
    value.stringValue = "\(controls.length)"
    reason.stringValue = switch controls.symbolsRule {
    case .free: ""
    case .refused: "Not allowed by this site"
    case .needed: "Needed by this site"
    }
    toggle.setAccessibilityHelp(reason.stringValue)
    SettingsSwitch.tint(app.palette.accent, toggle)
    if let before {
      if controls.length != before.length { AgentAskCard.announce("\(controls.length)") }
      if controls.symbols != before.symbols { AgentAskCard.announce(controls.symbols ? "On" : "Off") }
    }
    needsLayout = true
  }

  @objc private func slid() {
    let length = Int(slider.doubleValue.rounded())
    if length != shown?.length { setLength?(length) }
  }

  @objc private func switched() { setSymbols?(toggle.state == .on) }

  override func layout() {
    super.layout()
    guard let shown else { return }
    let appearance = effectiveAppearance, height = Self.rowHeight
    divider.backgroundColor = NSColor.line.cgColor(in: appearance)
    divider.frame = CGRect(x: 8, y: isAbove ? bounds.height - 7 : 6, width: bounds.width - 16, height: 1)
    let rows = [0, 1].map { CGRect(x: 8, y: (isAbove ? 0 : 13) + CGFloat($0) * height, width: bounds.width - 16, height: height) }
    func place(_ label: NSTextField, x: CGFloat, right: Bool = false, in row: CGRect) {
      let size = label.intrinsicContentSize
      label.frame = CGRect(x: right ? x - size.width + 2 : x - 2, y: row.minY + ((row.height - size.height) / 2).rounded(), width: size.width, height: size.height)
    }
    lengthTitle.textColor = .textPrimary
    value.textColor = .textPrimary
    symbolsTitle.textColor = shown.symbolsRule == .free ? .textPrimary : .textSecondary
    reason.textColor = .textSecondary
    place(lengthTitle, x: 20, in: rows[0])
    place(value, x: rows[0].maxX - 12, right: true, in: rows[0])
    let left = max(90, lengthTitle.frame.maxX + 12), sliderHeight = slider.intrinsicContentSize.height
    slider.frame = CGRect(x: left, y: rows[0].minY + ((height - sliderHeight) / 2).rounded(), width: bounds.width - 54 - left, height: sliderHeight)
    slider.trackFillColor = NSColor.textTertiary
    let standard = StrongPasswordChoice.standard.length, lengths = shown.lengths
    tick.isHidden = lengths.count == 1 || !lengths.contains(standard)
    if !tick.isHidden {
      let inset = slider.knobThickness / 2, along = CGFloat(standard - lengths.lowerBound) / CGFloat(lengths.count - 1)
      tick.backgroundColor = NSColor.textTertiary.cgColor(in: appearance)
      tick.frame = CGRect(x: slider.frame.minX + inset + (slider.frame.width - 2 * inset) * along - 1, y: slider.frame.midY + 9, width: 2, height: 4)
    }
    place(symbolsTitle, x: 20, in: rows[1])
    let size = toggle.intrinsicContentSize
    // The track ends under the length and the row's ⏎.
    toggle.frame = CGRect(x: rows[1].maxX - 12 + toggle.roomRightOfTrack - size.width, y: rows[1].minY + (height - size.height) / 2, width: size.width, height: size.height)
    place(reason, x: toggle.frame.minX - 8, right: true, in: rows[1])
  }

  final class LengthSlider: NSSlider {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func accessibilityValue() -> Any? { "\(Int(doubleValue.rounded()))" }
  }
}
