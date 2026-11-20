import AppKit
import DewCore
import SwiftUI

// Small AppKit bridges and modifiers shared by the content-area views.

// MARK: - Key monitor

/// Handles key-downs addressed to the hosting window while the view is on screen (modal Return/Esc, which must work
/// even while a page browser is first responder). The handler returns `true` to consume the event. Events that
/// complete IME composition (marked text in the first responder) are never intercepted. Not in a card that doesn't take
/// the keys (`modalTakesKeys`: another page's card in split view).
struct ContentKeyMonitor: NSViewRepresentable {
  let handler: @MainActor (NSEvent) -> Bool

  func makeNSView(context: Context) -> MonitorView {
    let view = MonitorView()
    view.handler = handler
    view.takesKeys = context.environment.modalTakesKeys
    return view
  }

  func updateNSView(_ view: MonitorView, context: Context) {
    view.handler = handler
    view.takesKeys = context.environment.modalTakesKeys
  }

  static func dismantleNSView(_ view: MonitorView, coordinator: ()) { view.stop() }

  final class MonitorView: NSView {
    var handler: (@MainActor (NSEvent) -> Bool)?
    var takesKeys = true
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
          guard let self, self.takesKeys, let window = self.window, event.window === window else { return false }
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
        .loopAnimationWrapper(.spring(response: intensity == .mega ? 2 : 1, dampingFraction: 0), value: isActive)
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
