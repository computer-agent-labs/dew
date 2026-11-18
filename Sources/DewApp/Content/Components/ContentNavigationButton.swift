import DewCore
import SwiftUI

/// The navigation button styles the content area uses: 12 pt medium
/// title, padding 8 (6 in modals, 10 "bloated"), radius 7 continuous, hover `.highlighted(.low)`, and the
/// `.navigation` press style (scale 0.98, action fired 0.15 s after the tap).
struct ContentNavigationButton: View {
  enum Style {
    case main, mainAlt, cancel
    /// `cancel` on a surface of this colour rather than the frame's.
    case cancelOn(Color)
    case plainFilled(Color)
  }

  @Environment(Palette.self) private var palette
  @State private var hovered = false

  let title: String
  var icon: String?
  let style: Style
  var fillSpace = true
  var inModal = false
  var bloated = false
  let action: () -> Void

  private var padding: CGFloat { bloated ? 10 : inModal ? 6 : 8 }

  private var background: Color {
    switch style {
    case .main: return palette.accent.highlighted(hovered ? .low : nil)
    case .mainAlt: return palette.accentAlt.highlighted(hovered ? .low : nil)
    case .cancel:
      return inModal ? palette.background.highlighted(.low).highlighted(hovered ? .low : nil) : palette.background
    case .cancelOn(let color):
      return color.highlighted(.low).highlighted(hovered ? .low : nil)
    case .plainFilled(let color):
      return color == Color.secondary ? color.opacity(hovered ? 0.5 : 0.3) : color.highlighted(hovered ? .low : nil)
    }
  }

  private var textColor: Color {
    switch style {
    case .main, .mainAlt, .plainFilled: return palette.background
    case .cancel, .cancelOn: return .secondary
    }
  }

  var body: some View {
    Button(action: action) {
      HStack(spacing: 4) {
        if let icon {
          ContentIconView(icon: icon, color: textColor)
            .font(.system(size: 12))
            .frame(width: 20, height: 15)
        }
        Text(title)
          .font(.system(size: 12))
          .fontWeight(.medium)
          .foregroundStyle(textColor)
      }
      .lineLimit(1)
      .padding(padding)
      .frame(maxWidth: fillSpace ? .infinity : nil)
      .contentShape(Rectangle())
      .background(background)
      .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
    .buttonStyle(ContentBouncyPrimitiveButtonStyle(scale: 0.98, delay: .milliseconds(150)))
    // Pointer action: none — the hover look
    .onHover { hovered = $0 }
  }
}

/// `ButtonStyles.PrimitiveBouncy`: shrinks while pressed, triggers after an optional (cancellable) delay.
struct ContentBouncyPrimitiveButtonStyle: PrimitiveButtonStyle {
  let scale: CGFloat
  var delay: Duration?

  func makeBody(configuration: Configuration) -> some View {
    BouncyBody(configuration: configuration, scale: scale, delay: delay)
      .dewButtonPointer()
  }

  struct BouncyBody: View {
    let configuration: Configuration
    let scale: CGFloat
    let delay: Duration?
    @State private var isPressed = false
    @State private var pending: Task<Void, Never>?

    var body: some View {
      configuration.label
        .scaleEffect(isPressed ? scale : 0.9999)
        .animationWrapper(isPressed ? .interactiveSpring() : .spring(response: 0.2, dampingFraction: 0.3), value: isPressed)
        // Pointer action: none — the press look
        .onLongPressGesture(minimumDuration: .infinity, maximumDistance: .infinity, perform: {}, onPressingChanged: { isPressed = $0 })
        .simultaneousGesture(TapGesture(count: 1).onEnded {
          guard let delay else { return configuration.trigger() }
          pending?.cancel()
          pending = Task { @MainActor in
            do { try await Task.sleep(for: delay) } catch { return }
            configuration.trigger()
          }
        })
    }
  }
}
