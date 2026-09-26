import AppKit
import ObjectiveC
import DewCore
import SwiftUI

// Small AppKit bridges and modifiers shared by the content-area views.

// MARK: - Key monitor

/// Handles key-downs addressed to the hosting window while the view is on screen (modal Return/Esc, which must work
/// even while a page browser is first responder). The handler returns `true` to consume the event. Events that
/// complete IME composition (marked text in the first responder) are never intercepted.
struct ContentKeyMonitor: NSViewRepresentable {
  let handler: @MainActor (NSEvent) -> Bool

  func makeNSView(context: Context) -> MonitorView {
    let view = MonitorView()
    view.handler = handler
    return view
  }

  func updateNSView(_ view: MonitorView, context: Context) { view.handler = handler }

  static func dismantleNSView(_ view: MonitorView, coordinator: ()) { view.stop() }

  final class MonitorView: NSView {
    var handler: (@MainActor (NSEvent) -> Bool)?
    private var monitor: Any?

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      window == nil ? stop() : start()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private func start() {
      guard monitor == nil else { return }
      monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
        nonisolated(unsafe) let event = event
        let consumed = MainActor.assumeIsolated { () -> Bool in
          guard let self, let window = self.window, event.window === window else { return false }
          if let editor = window.firstResponder as? NSTextView, editor.hasMarkedText() { return false }
          return self.handler?(event) == true
        }
        return consumed ? nil : event
      }
    }

    func stop() {
      if let monitor { NSEvent.removeMonitor(monitor) }
      monitor = nil
    }
  }
}

extension NSEvent {
  /// Return / keypad Enter.
  var isReturnKey: Bool { keyCode == 36 || keyCode == 76 }
  var isEscapeKey: Bool { keyCode == 53 }
  var significantModifiers: NSEvent.ModifierFlags { modifierFlags.intersection([.command, .option, .control, .shift]) }

  /// Matches key-cap tokens like `["option", "D"]` or `["shift", "arrow.right"]`.
  func matches(keyCapTokens tokens: [String]) -> Bool {
    guard !tokens.isEmpty else { return false }
    var flags: NSEvent.ModifierFlags = []
    var key: String?
    for token in tokens {
      switch token.lowercased() {
      case "command": flags.insert(.command)
      case "option": flags.insert(.option)
      case "control": flags.insert(.control)
      case "shift": flags.insert(.shift)
      default: key = token.lowercased()
      }
    }
    guard significantModifiers == flags, let key else { return false }
    switch key {
    case "return": return isReturnKey
    case "esc", "escape": return isEscapeKey
    case "arrow.right", "→": return keyCode == 124
    case "arrow.left", "←": return keyCode == 123
    case "arrow.up", "↑": return keyCode == 126
    case "arrow.down", "↓": return keyCode == 125
    case "space": return keyCode == 49
    default: return charactersIgnoringModifiers?.lowercased() == key
    }
  }
}

// MARK: - Scroll wheel

/// Reports scroll-wheel deltas over the view without taking part in hit-testing (old `.onScroll`).
struct ContentScrollWheelReader: NSViewRepresentable {
  let onScroll: @MainActor (NSEvent) -> Void

  func makeNSView(context: Context) -> ReaderView {
    let view = ReaderView()
    view.onScroll = onScroll
    return view
  }

  func updateNSView(_ view: ReaderView, context: Context) { view.onScroll = onScroll }

  static func dismantleNSView(_ view: ReaderView, coordinator: ()) { view.stop() }

  final class ReaderView: NSView {
    var onScroll: (@MainActor (NSEvent) -> Void)?
    private var monitor: Any?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      guard window != nil else { return stop() }
      guard monitor == nil else { return }
      monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
        nonisolated(unsafe) let event = event
        MainActor.assumeIsolated {
          guard let self, let window = self.window, event.window === window else { return }
          let point = self.convert(event.locationInWindow, from: nil)
          if self.bounds.contains(point) { self.onScroll?(event) }
        }
        return event
      }
    }

    func stop() {
      if let monitor { NSEvent.removeMonitor(monitor) }
      monitor = nil
    }
  }
}

// MARK: - Visual effect

/// `VisualEffect` with an explicit state (the placeholder uses `.active` even when the window is inactive).
struct ContentVisualEffect: NSViewRepresentable {
  var material: NSVisualEffectView.Material = .fullScreenUI
  var blendingMode: NSVisualEffectView.BlendingMode = .withinWindow
  var state: NSVisualEffectView.State = .active

  func makeNSView(context: Context) -> NSVisualEffectView {
    let view = NSVisualEffectView()
    view.material = material
    view.blendingMode = blendingMode
    view.state = state
    return view
  }

  func updateNSView(_ view: NSVisualEffectView, context: Context) {
    view.material = material
    view.blendingMode = blendingMode
    view.state = state
  }
}

// MARK: - Modifiers

/// `Utils/PulsingModifier.swift`: undamped spring "breathing" while enabled.
struct ContentPulsing: ViewModifier {
  enum Intensity: CGFloat { case soft = 1.01, regular = 1.05, strong = 1.1, mega = 1.5 }
  var enabled: Bool
  var intensity: Intensity
  @State private var isActive = false

  func body(content: Content) -> some View {
    if enabled {
      content
        .rotationEffect(intensity == .strong && isActive ? .degrees(-4) : .zero)
        .scaleEffect(isActive ? intensity.rawValue : 1)
        .onAppear { isActive = true }
        .onDisappear { isActive = false }
        .animationWrapper(.spring(response: intensity == .mega ? 2 : 1, dampingFraction: 0), value: isActive)
    } else {
      content
    }
  }
}

/// `Utils/AnimatedStrikethrough.swift`: a 2 pt bar grows across the text (0.2 s, delayed 0.2 s when appearing).
struct ContentAnimatedStrikethrough: ViewModifier {
  let visible: Bool
  let color: Color

  func body(content: Content) -> some View {
    ZStack(alignment: .leading) {
      content
        .layoutPriority(1)
        .opacity(visible ? 0.5 : 1)
      RoundedRectangle(cornerRadius: 2)
        .fill(color)
        .frame(height: 2)
        .frame(maxWidth: visible ? nil : 0)
        .offset(y: 1)
    }
    .animationWrapper(.easeInOut(duration: 0.2).delay(visible ? 0.2 : 0), value: visible)
  }
}

/// `Utils/SpaciousTextFieldStyle.swift`.
struct ContentSpaciousTextField: ViewModifier {
  @Environment(Palette.self) private var palette
  var inModal = false

  func body(content: Content) -> some View {
    content
      .textFieldStyle(.plain)
      .padding(.vertical, 8)
      .padding(.horizontal, 10)
      .background(inModal ? palette.background.highlighted(.low).opacity(0.7) : palette.background)
      .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
  }
}

extension View {
  func contentPulsing(_ enabled: Bool = true, intensity: ContentPulsing.Intensity = .regular) -> some View {
    modifier(ContentPulsing(enabled: enabled, intensity: intensity))
  }

  func contentAnimatedStrikethrough(_ visible: Bool, color: Color = .primary) -> some View {
    modifier(ContentAnimatedStrikethrough(visible: visible, color: color))
  }

  func contentSpaciousTextField(inModal: Bool = false) -> some View {
    modifier(ContentSpaciousTextField(inModal: inModal))
  }
}

// MARK: - Per-object storage

/// One lazily created companion object per owner (e.g. per `AppState` / per extensions controller), stored as an
/// associated object so no global state is needed.
@MainActor
enum ContentAssociated {
  static func value<Value: AnyObject>(for owner: AnyObject, key: UnsafeRawPointer, make: () -> Value) -> Value {
    if let existing = objc_getAssociatedObject(owner, key) as? Value { return existing }
    let value = make()
    objc_setAssociatedObject(owner, key, value, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    return value
  }
}

/// Stable addresses used as associated-object keys.
enum ContentAssociationKeys {
  nonisolated(unsafe) static let wallpaper = UnsafeMutableRawPointer.allocate(byteCount: 1, alignment: 1)
}
