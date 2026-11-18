import AppKit
import DewCore
import SwiftUI

/// Custom stoplights:
/// three 12 pt circles, spacing 7 — raspberry (close), mandarin (minimize), fig (the system's zoom button underneath:
/// hover opens macOS's window menu, click = full screen, ⌥-click zooms; `nativeZoomButton`).
/// Fill = colour with a 1 pt `colour@50%` multiply stroke; hovering a button reveals its heavy rounded glyph
/// (colour@50%, multiply). Window not key → fill `gray@50%`, stroke `secondary@50%`, on easeInOut 0.2 s
/// (`keyWindowFade`). `easeInOut(0.1)` hover.
/// The container hides it in full screen (native stoplights are shown there).
struct TrafficLightsView: View {
  @Environment(AppState.self) private var app

  var body: some View {
    let isKey = app.isKeyWindow
    HStack(spacing: Metrics.stoplightSpacing) {
      TrafficLightButton(color: .accentComplement, icon: "multiply", label: "Close", isKey: isKey, identifier: "topbar.trafficLights.close") {
        closeWindow()
      }
      TrafficLightButton(color: .accentMain, icon: "minus", label: "Minimize", isKey: isKey, identifier: "topbar.trafficLights.minimize") {
        mainWindow?.miniaturize(nil)
      }
      TrafficLightButton(color: .accentSide, icon: "arrow.up.backward.and.arrow.down.forward", label: nil, isKey: isKey,
                         identifier: "topbar.trafficLights.fullScreen", action: nil)
    }
    .contentShape(RoundedRectangle(cornerRadius: (Metrics.stoplightSize + 10) / 2))
    .frame(alignment: .leading)
    // Grey while the window isn't key, fading on the dim's 0.2 s curve (the root no longer carries a key change).
    .keyWindowFade()
    // A modal's backdrop and onboarding cover the whole window, stoplights included (a mini-window's modal covers only
    // its page). Behind a modal the button stays, hidden: modals come and go all the time (⌘T, ⌘K, Esc).
    .nativeZoomButtonActive(app.onboarding == nil)
    .nativeZoomButtonShown(!app.isAnyModalShowing)
  }

  private var mainWindow: NSWindow? { app.window ?? NSApp.keyWindow }

  /// This window, when another browser window is open (its workspace keeps everything). The last one: old behaviour,
  /// every other window closes first (mini-windows, PiP…), then this one, so the app quits
  /// (`applicationShouldTerminateAfterLastWindowClosed`; `BrowserWindows.close`).
  private func closeWindow() {
    app.services.windows.close(app)
  }
}

private struct TrafficLightButton: View {
  let color: Color
  let icon: String
  /// What VoiceOver says (else the glyph's name: "multiply", "minus"); nil for the fig light, whose system zoom button
  /// speaks for it.
  let label: String?
  let isKey: Bool
  let identifier: String
  /// nil: the system's zoom button takes the clicks (`nativeZoomButton`).
  let action: (() -> Void)?

  @Environment(AppState.self) private var app
  @State private var hovered = false

  private let size = Metrics.stoplightSize

  /// `minus` is drawn at (size / 2)·√2 so it reads as wide as the diagonal glyphs.
  private var glyphSize: CGFloat { icon == "minus" ? (size / 2) * 2.squareRoot() : size / 2 }

  var body: some View {
    Group {
      if let action {
        Button(action: action) { light }
          .buttonStyle(.dewPlain)
          // Pointer action: none — the lights' glyphs
          .onHover { hover($0) }
          .accessibilityLabel(label ?? "")
      } else {
        light.nativeZoomButton { hover($0) }
          .accessibilityHidden(true)
      }
    }
    .animationWrapper(.easeInOut(duration: 0.1), value: hovered)
    .accessibilityIdentifier(identifier)
  }

  private var light: some View {
    ZStack(alignment: .center) {
      Circle()
        .fill(isKey ? color : Color.gray.opacity(0.5))
        .frame(width: size, height: size)
      Circle()
        .strokeBorder(isKey ? color.opacity(0.5) : Color.secondary.opacity(0.5), lineWidth: 1)
        .blendMode(.multiply)
        .frame(width: size, height: size)
      Image(systemName: icon)
        .resizable()
        .font(.system(size: 12, weight: .heavy, design: .rounded))
        .foregroundStyle(color.opacity(0.5))
        .opacity(hovered ? 1 : 0)
        .blendMode(.multiply)
        .aspectRatio(contentMode: .fit)
        .frame(width: glyphSize, height: glyphSize)
    }
  }

  private func hover(_ hovering: Bool) { hovered = hovering && !app.sidebar.isDragging }
}

extension EnvironmentValues {
  /// False where a fig light shows but mustn't be the system's zoom button: covered (the band's stoplights under the
  /// floating sidebar's panel, which has its own; onboarding); behind a modal it's hidden instead
  /// (`nativeZoomButtonShown`). AppKit's tracking ignores SwiftUI's opacity, hit testing and the views over it: the
  /// invisible button would still open macOS's menu there.
  @Entry var nativeZoomButtonActive = true

  /// False where a fig light's button must not act for a moment but will again (behind a modal): it stays in the
  /// window, hidden, instead of being taken away. A new one is a whole SwiftUI view inside AppKit on macOS 26 and 27
  /// (`ThemeWidgetView`): made again on every modal's close, it was about 2 ms of the close's first layout (a ⌘T
  /// close trace, 2026-11-15). A hidden view gets no clicks, no hover and no VoiceOver. Not for onboarding: its intro
  /// fades the window's stoplights through `standardWindowButton`, which would find this one.
  @Entry var nativeZoomButtonShown = true
}

extension View {
  /// The fig lights in this view act as the system's zoom button only while `active` (and active further up).
  func nativeZoomButtonActive(_ active: Bool) -> some View {
    transformEnvironment(\.nativeZoomButtonActive) { $0 = $0 && active }
  }

  /// The fig lights in this view keep the system's zoom button but hide it while `shown` is false (`nativeZoomButtonShown`).
  func nativeZoomButtonShown(_ shown: Bool) -> some View {
    transformEnvironment(\.nativeZoomButtonShown) { $0 = $0 && shown }
  }

  /// Makes this fig light the system's zoom button while it may act as one (its host enabled and
  /// `nativeZoomButtonActive`): the nearest `nativeZoomButtonHost` lays the button over it. Taken away, it ends the
  /// light's hover; put back under the pointer, it reports it.
  func nativeZoomButton(onHover: @escaping @MainActor (Bool) -> Void) -> some View {
    modifier(NativeZoomButtonSlotModifier(onHover: onHover))
  }

  /// Lays the system's zoom button (`NativeZoomButtonSurface`) over each fig light in this view that may act as one.
  /// Put it on a view that stays while the stoplights come and go: a light on its way out stops asking for the button
  /// at once, but whatever is inside the light stays until its fade ends, no longer updated (SwiftUI freezes a removed
  /// subtree), so a button laid inside it would still open the menu there. The button doesn't fade either.
  func nativeZoomButtonHost() -> some View {
    overlayPreferenceValue(NativeZoomButtonSlots.self) { slots in
      GeometryReader { proxy in
        ForEach(slots, id: \.id) { slot in
          let rect = proxy[slot.bounds]
          NativeZoomButtonSurface(onHover: slot.onHover, shown: slot.shown)
            .accessibilityHidden(!slot.shown)
            .frame(width: rect.width, height: rect.height)
            .offset(x: rect.minX, y: rect.minY)
            .transition(.identity)
        }
      }
    }
    // Hosted here, not again further up.
    .transformPreference(NativeZoomButtonSlots.self) { $0 = [] }
  }
}

/// A fig light asking its host for the system's zoom button.
private struct NativeZoomButtonSlot {
  let id: UUID
  let bounds: Anchor<CGRect>
  let onHover: @MainActor (Bool) -> Void
  /// False: the button stays, hidden (`nativeZoomButtonShown`).
  let shown: Bool
}

private struct NativeZoomButtonSlots: PreferenceKey {
  static var defaultValue: [NativeZoomButtonSlot] { [] }

  static func reduce(value: inout [NativeZoomButtonSlot], nextValue: () -> [NativeZoomButtonSlot]) {
    value += nextValue()
  }
}

private struct NativeZoomButtonSlotModifier: ViewModifier {
  let onHover: @MainActor (Bool) -> Void
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.nativeZoomButtonActive) private var isActive
  @Environment(\.nativeZoomButtonShown) private var isShown
  @State private var id = UUID()

  func body(content: Content) -> some View {
    let live = isEnabled && isActive
    let shown = isShown
    content
      .anchorPreference(key: NativeZoomButtonSlots.self, value: .bounds) {
        live ? [NativeZoomButtonSlot(id: id, bounds: $0, onHover: onHover, shown: shown)] : []
      }
      .onChange(of: live && shown) { _, acting in if !acting { onHover(false) } }
  }
}

/// The system's zoom button, invisible, laid over a fig light (`nativeZoomButtonHost`) so it acts like the native green
/// one on the window hosting it: hovering opens macOS's window menu (Move & Resize, Fill & Arrange, Full Screen, Move
/// to <display>), a click toggles full screen, ⌥-click zooms. The light underneath draws it; `onHover` reveals the
/// light's glyph.
struct NativeZoomButtonSurface: NSViewRepresentable {
  var onHover: @MainActor (Bool) -> Void
  /// False: hidden, not taken away (`nativeZoomButtonShown`).
  var shown = true

  func makeNSView(context: Context) -> NativeZoomButtonNSView { NativeZoomButtonNSView() }

  func updateNSView(_ view: NativeZoomButtonNSView, context: Context) {
    view.onHover = onHover
    view.setShown(shown)
  }
}

final class NativeZoomButtonNSView: TopBarTrackingNSView {
  /// Transparent parent: the button is still hit-tested, hover-tracked and accessible, but never drawn.
  private let veil = NSView()
  private let button = NSWindow.standardWindowButton(.zoomButton, for: [.titled, .closable, .miniaturizable, .resizable])

  override init(frame: NSRect) {
    super.init(frame: frame)
    veil.alphaValue = 0
    addSubview(veil)
    if let button { veil.addSubview(button) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func layout() {
    super.layout()
    veil.frame = bounds
    button?.frame = veil.bounds
  }

  /// The system's button inside, for tests.
  var systemButton: NSButton? { button }

  /// Set while hidden if the button was enabled: it's disabled then, and enabled again when shown.
  private var disabledWhileHidden = false

  /// Hidden behind a modal (`nativeZoomButtonShown`), and disabled too: the button tracks the pointer itself
  /// (`ThemeWidgetView`), and a disabled one opens no window menu even if that tracking still fires. Shown again, it's
  /// enabled again if it was before.
  func setShown(_ shown: Bool) {
    guard isHidden == shown else { return }
    if shown {
      if disabledWhileHidden { button?.isEnabled = true }
      disabledWhileHidden = false
      isHidden = false
    } else {
      if let button, button.isEnabled {
        button.isEnabled = false
        disabledWhileHidden = true
      }
      isHidden = true
    }
  }

  // Hidden behind a modal (`nativeZoomButtonShown`): the hover ends, and shown again under a still pointer it's reported,
  // as a new button's was when it came into the window.
  override func viewDidHide() {
    super.viewDidHide()
    endHover()
  }

  override func viewDidUnhide() {
    super.viewDidUnhide()
    reportHoverUnderPointer()
  }

  // Pointer action: none — the hidden zoom button's hover look
  override func mouseEntered(with event: NSEvent) {
    guard !isHiddenOrHasHiddenAncestor else { return }
    super.mouseEntered(with: event)
  }
}
