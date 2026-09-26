import DewCore
import SwiftUI

/// Bottom-centre toast stack, 350 wide.
/// The shell places this full-window; only the cards and the "Clear all" capsule are hit-testable — the rest of
/// the window must remain click-through.
struct ToastStackView: View {
  @Environment(AppState.self) private var app

  private var toasts: [Toast] { app.toasts.visibleToasts }

  var body: some View {
    VStack(spacing: 0) {
      Spacer(minLength: 0)

      if !toasts.isEmpty {
        VStack(spacing: 5) {
          HStack {
            Spacer(minLength: 0)
            if app.toasts.showsClearAll {
              clearAllButton
            }
          }

          VStack(spacing: 0) {
            ForEach(Array(toasts.enumerated()), id: \.element.id) { index, toast in
              ToastCardView(toast: toast)
                .modifier(ToastDepthLayout(index: index, count: toasts.count, hovered: app.toasts.isHovered))
            }
          }
        }
        .padding(.top, 20)
        .clipped()
        .frame(width: 350)
        .padding(.horizontal, 20)
        .padding(.bottom, 13)
        .onHover { app.toasts.isHovered = $0 }
        .animationWrapper(.spring(dampingFraction: toasts.count <= 1 ? 0.55 : 0.8), value: toasts.count)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .allowsHitTesting(false)
    .accessibilityIdentifier("content.toastStack")
  }

  private var clearAllButton: some View {
    Button { app.toasts.clearAll() } label: {
      Text("Clear all")
        .font(.system(size: 12))
        .foregroundStyle(Color.secondary.opacity(0.7))
        .padding(.vertical, 4)
        .padding(.horizontal, 8)
    }
    .buttonStyle(.plain)
    .background(Capsule().fill(Color.staticBackground))
    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.3), lineWidth: 0.5))
    .allowsHitTesting(true)
    .transition(.opacity)
    .accessibilityIdentifier("toastStack.clearAll")
  }
}

/// Stacking depth: older cards shrink/fade and peek above the next one at
/// rest, and fan out with 10 pt gaps at full size while hovered (`ContentFeedbackMath.ToastStackLayout`).
private struct ToastDepthLayout: ViewModifier {
  let index: Int
  let count: Int
  let hovered: Bool
  @State private var height: CGFloat = 0

  func body(content: Content) -> some View {
    let position = ToastStackLayout.position(index: index, count: count)
    let scale = ToastStackLayout.scale(position: position, hovered: hovered)
    let opacity = ToastStackLayout.opacity(position: position, hovered: hovered)
    content
      .transition(.move(edge: .bottom).combined(with: .opacity))
      .scaleEffect(x: scale, y: scale, anchor: .top)
      .opacity(opacity)
      .readHeight { height = $0 }
      .padding(.bottom, ToastStackLayout.bottomPadding(index: index, count: count, hovered: hovered, height: height))
      .animationWrapper(.interactiveSpring(response: 0.5, dampingFraction: 0.55), value: hovered)
  }
}

/// A single toast card: icon column, title/text, dismiss, action pill, optional progress bar.
private struct ToastCardView: View {
  let toast: Toast
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  private var iconColor: Color {
    switch toast.iconColorRole {
    case .success: return .success
    case .failure: return .alert
    case .accent: return palette.accent
    case .accentAlt: return palette.accentAlt
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack(alignment: .center, spacing: 0) {
        Image(systemName: toast.icon)
          .font(.system(size: 18, weight: .bold, design: .rounded))
          .foregroundStyle(iconColor)
          .frame(width: 30, alignment: .leading)

        Text(toast.title)
          .font(.body.weight(.medium))
          .foregroundStyle(.primary)
          .lineLimit(1)

        Spacer(minLength: 8)

        if toast.showsDismissButton {
          Button { app.toasts.dismiss(id: toast.id) } label: {
            Image(systemName: "multiply")
              .font(.system(size: 13, weight: .semibold))
              .foregroundStyle(Color.secondary.opacity(0.9))
          }
          .buttonStyle(.plain)
          .accessibilityIdentifier("toast.dismiss.\(toast.id)")
        }
      }

      if !toast.text.isEmpty {
        Text(toast.text)
          .font(.body)
          .foregroundStyle(.secondary)
          .padding(.leading, 30)
          .lineLimit(3)
      }

      if let action = toast.action {
        ToastActionPill(action: action) { app.toasts.performAction(id: toast.id) }
          .padding(.leading, 30)
      }

      if let progress = toast.progress {
        ToastProgressBar(progress: progress)
          .padding(.top, 5)
      }
    }
    .padding(.top, 15)
    .padding(.horizontal, 18)
    .padding(.bottom, 15)
    .background(palette.background)
    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 7, style: .continuous)
        .strokeBorder(Color.primary.opacity(0.3), lineWidth: 0.5)
    )
    .shadow(color: .black.opacity(0.05), radius: 20)
    .shadow(color: .black.opacity(0.06), radius: 10)
    .shadow(color: .black.opacity(0.18), radius: 2)
    .allowsHitTesting(true)
    .accessibilityIdentifier("toast.\(toast.id)")
  }
}

/// Main action pill: accent title + arrow, or key caps when `shortcutHint` is set ("Undo ⌘Z").
private struct ToastActionPill: View {
  let action: Toast.Action
  let perform: () -> Void
  @Environment(Palette.self) private var palette

  var body: some View {
    Button(action: perform) {
      HStack(spacing: 4) {
        Text(action.title)
          .font(.system(size: 12, weight: .semibold, design: .rounded))
        if action.shortcutHint.isEmpty {
          Image(systemName: "arrow.right")
            .font(.system(size: 12, weight: .semibold))
        } else {
          ContentKeyCapRow(keys: action.shortcutHint, size: 18, style: .text)
        }
      }
      .foregroundStyle(palette.accent)
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("toast.action")
  }
}

/// 3 pt download-style progress bar.
private struct ToastProgressBar: View {
  let progress: Double
  @Environment(Palette.self) private var palette

  var body: some View {
    GeometryReader { proxy in
      ZStack(alignment: .leading) {
        RoundedRectangle(cornerRadius: 1.5).fill(palette.background.highlighted(.low))
        RoundedRectangle(cornerRadius: 1.5).fill(palette.accent)
          .frame(width: proxy.size.width * max(0, min(1, progress)))
      }
    }
    .frame(height: 3)
  }
}

private struct ToastCardHeightKey: PreferenceKey {
  static let defaultValue: CGFloat = 0
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

private extension View {
  func readHeight(_ onChange: @escaping (CGFloat) -> Void) -> some View {
    background(GeometryReader { proxy in
      Color.clear.preference(key: ToastCardHeightKey.self, value: proxy.size.height)
    })
    .onPreferenceChange(ToastCardHeightKey.self, perform: onChange)
  }
}
