import AppKit
import DewCore

/// "Connect Apple Passwords" (design rule K8, the skinny dialog): macOS shows a 6-digit code in its own panel, and the
/// person types it here, in the sign-in's code field. Six digits check at once, as the sign-in's do. While Dew waits for
/// the helper, a small spinner shows in the field (K26). A wrong code clears the field and says so in one red line under
/// it (K27); a helper that didn't answer says that, and the main button becomes Try again where Connect was.
/// Cancel, Esc or a click outside leaves the choice as it was (`PasswordsSystem.connectApplePasswords`).
@MainActor
enum ApplePasswordsConnectCard {
  static let title = "Connect Apple Passwords"
  static let text = "Enter the code your Mac shows."
  static let wrongCode = "Wrong code. Enter the new code."
  static let notAnswering = "Apple Passwords didn't respond."
  static let connectID = "applePasswords.connect"

  static func card(app: AppState, system: PasswordsSystem) -> NSView {
    guard let connect = system.connecting else {
      return PromptCard(app: app, title: title, icon: "key.fill", text: nil, buttons: [], identifier: "modal.connectApplePasswords")
    }
    let entry = CodeEntry(connect: connect)
    var card: PromptCard?
    let made = PromptCard(app: app, title: title, iconSpec: .symbol("person.badge.key.fill"), text: text, buttons: [
      PromptCard.Button(title: "Cancel", role: .cancelAction, testID: "applePasswords.cancel") { [weak system] in
        system?.cancelConnectingApplePasswords()
      },
      PromptCard.Button(title: "Connect", role: .mainAction, testID: connectID) { [weak entry] in entry?.connectPressed() },
    ], content: entry, contentSpacing: 12, keyRowAlways: false, identifier: "modal.connectApplePasswords")
    card = made
    entry.onStep = { [weak card] step in
      card?.retitleButton(connectID, to: step == .notAnswering ? "Try again" : "Connect")
    }
    entry.show(connect.step)
    return made
  }

  /// The code field, its spinner, and the line under it (the same height with or without words, so nothing moves).
  final class CodeEntry: NSView, NSTextFieldDelegate, WidthMeasured {
    private let connect: ApplePasswordsConnect
    let code = SignInField(placeholder: "6-digit code", size: 15, weight: .medium, design: .monospaced, contentType: .oneTimeCode)
    private let spinner = NSProgressIndicator()
    private let line = Label(labelWithString: "")
    /// Measures the lines `line` can show, set up as it is.
    private let measure = Label(labelWithString: "")
    var onStep: ((ApplePasswordsConnect.Step) -> Void)?
    private var observing = true

    init(connect: ApplePasswordsConnect) {
      self.connect = connect
      super.init(frame: .zero)
      code.field.delegate = self
      AccessibilityFixes.setIdentifier("applePasswords.code", on: code.field)
      ViewAnchors.tag(code, "applePasswords.code")
      addSubview(code)
      spinner.style = .spinning
      spinner.controlSize = .small
      spinner.isIndeterminate = true
      spinner.isDisplayedWhenStopped = false
      addSubview(spinner)
      for label in [line, measure] {
        DewType.track(label, 13)
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = 2
      }
      line.textColor = .alert
      line.setAccessibilityIdentifier("applePasswords.error")
      ViewAnchors.tag(line, "applePasswords.error")
      addSubview(line)
      follow()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    /// The step as it changes (`ApplePasswordsConnect` is observable).
    private func follow() {
      withObservationTracking { _ = connect.step } onChange: { [weak self] in
        Task { @MainActor [weak self] in
          guard let self, self.observing else { return }
          self.show(self.connect.step)
          self.follow()
        }
      }
    }

    func show(_ step: ApplePasswordsConnect.Step) {
      let waiting = step == .asking || step == .checking
      if waiting { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
      code.isEnabled = step == .enterCode || step == .wrongCode
      switch step {
      case .wrongCode:
        code.value = ""
        line.stringValue = ApplePasswordsConnectCard.wrongCode
      case .notAnswering:
        line.stringValue = ApplePasswordsConnectCard.notAnswering
      case .enterCode:
        line.stringValue = ""
      default: break
      }
      if code.isEnabled, window?.firstResponder !== code.field.currentEditor() { window?.makeFirstResponder(code.field) }
      onStep?(step)
      needsLayout = true
    }

    func connectPressed() {
      if connect.step == .notAnswering { connect.start() } else { connect.submit(code.value) }
    }

    func controlTextDidChange(_ obj: Notification) {
      let digits = String(code.value.filter(\.isNumber).prefix(6))
      if digits != code.value { code.value = digits }
      if digits.count == 6 { connect.submit(digits) }
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if window == nil {
        observing = false
        // Gone without a code that checked out (Esc, a click outside, another modal): the choice stays as it was.
        if connect.step != .connected { connect.cancel() }
      } else if code.isEnabled {
        window?.makeFirstResponder(code.field)
      }
    }

    /// Room for the tallest line it can show at `width` (one that wraps takes two), whatever shows now: the card is
    /// measured once, so a line that comes neither moves the buttons nor pushes them to its edge (design rule S4).
    private func lineHeight(width: CGFloat) -> CGFloat {
      [" ", ApplePasswordsConnectCard.wrongCode, ApplePasswordsConnectCard.notAnswering].map { text in
        measure.stringValue = text
        return ceil(measure.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 200)).height ?? 0)
      }.max() ?? 0
    }

    func height(width: CGFloat) -> CGFloat { code.height + 8 + lineHeight(width: width) }

    override func layout() {
      super.layout()
      let w = bounds.width
      code.frame = CGRect(x: 0, y: 0, width: w, height: code.height)
      let s: CGFloat = 16
      spinner.frame = CGRect(x: w - 12 - s, y: (code.height - s) / 2, width: s, height: s)
      line.frame = CGRect(x: 0, y: code.height + 8, width: w, height: lineHeight(width: w))
    }
  }
}
