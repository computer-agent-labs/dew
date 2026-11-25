import DewCore
import SwiftUI

/// Bottom-centre toast stack, 350 wide. Stack
/// chrome, depth layout, clip and shadows: DewCore `ToastStack`; this view supplies the cards and the hover / "Clear
/// all" state. The shell places it full-window; only the cards and the "Clear all" capsule are hit-testable — the rest
/// of the window stays click-through because the spacer and the empty frame have no content shape. No
/// `.allowsHitTesting(false)` here: on a container it also switches off the cards' ✕, action pills, hover fan-out and
/// "Clear all", and a descendant's `.allowsHitTesting(true)` can't turn it back on.
struct ToastStackView: View {
  /// The main window's stack (over its whole frame): it keeps clear of a chat's composer (`ToastPlacement`). A
  /// mini-window's stays at its card's bottom.
  var keepsClearOfComposers = false
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  @State private var size: CGSize = .zero
  @State private var stackHeight: CGFloat = 0

  private var toasts: [Toast] { app.toasts.visibleToasts }

  /// How far up it sits so its cards cover no composer (0 elsewhere).
  private var lift: CGFloat {
    guard keepsClearOfComposers, !app.toastAvoids.isEmpty else { return 0 }
    let cards = stackHeight - ToastStack<Toast, EmptyView>.clipMargin - ToastStack<Toast, EmptyView>.bottomMargin
    return ToastPlacement.lift(in: size, cardsHeight: cards, avoiding: ToastPlacement.areas(Array(app.toastAvoids.values)),
                               width: ToastStack<Toast, EmptyView>.width, margin: ToastStack<Toast, EmptyView>.bottomMargin)
  }

  var body: some View {
    VStack(spacing: 0) {
      Spacer(minLength: 0)

      if !toasts.isEmpty {
        ToastStack(items: toasts, hovered: app.toasts.isHovered, showsClearAll: app.toasts.showsClearAll,
                   glass: palette.glassFrame, onHover: { app.toasts.isHovered = $0 }, onClearAll: { app.toasts.clearAll() }) { toast in
          ToastCardView(toast: toast)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { stackHeight = $0 }
        .padding(.bottom, lift)
        .transition(.move(edge: .bottom))
      }
    }
#if DEW_E2E
    .modifier(ToastSlideProbe(progress: toasts.isEmpty ? 0 : 1))
#endif
    .animationWrapper(.spring(dampingFraction: 0.55), value: toasts.isEmpty)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    // The whole window's size (the stack's own frame is only its column).
    .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
    .accessibilityIdentifier("content.toastStack")
  }
}

/// A single toast card: icon column, title/text, dismiss, action pill, optional progress bar.
private struct ToastCardView: View {
  let toast: Toast
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.colorSchemeContrast) private var contrast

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
          .font(.system(size: 16, weight: .semibold, design: .rounded))
          .foregroundStyle(iconColor)
          .frame(width: 30, alignment: .leading)

        Text(toast.title)
          .font(.body.weight(.semibold))
          .foregroundStyle(.primary)
          .lineLimit(1)

        Spacer(minLength: 8)

        if toast.showsDismissButton {
          Button { app.toasts.dismissByPerson(id: toast.id) } label: {
            Image(systemName: "multiply")
              .font(.system(size: 13, weight: .semibold))
              .foregroundStyle(Color.secondary.opacity(0.9))
          }
          .buttonStyle(.dewPlain)
          .accessibilityLabel("Dismiss")
          .accessibilityIdentifier("toast.dismiss.\(toast.id)")
          .e2eFrame("toast.dismiss.\(toast.id)")
        }
      }

      if !toast.text.isEmpty {
        Text(toast.text)
          .font(.body)
          .foregroundStyle(.secondary)
          .padding(.leading, 30)
          .lineLimit(3)
      }

      if let struck = toast.struckText, !struck.isEmpty {
        Text(struck)
          .font(.callout)
          .strikethrough()
          .foregroundStyle(.tertiary)
          .padding(.leading, 30)
          .lineLimit(1)
          .truncationMode(.middle)
      }

      if !toast.keys.isEmpty {
        HStack(spacing: 6) {
          if let label = toast.keysLabel {
            Text(label)
              .font(.body)
              .foregroundStyle(.secondary)
          }
          if toast.glassKeys {
            HStack(spacing: 3) {
              // In menu order, as every other key row in Dew (the store's raw order showed ⌘⌥).
              ForEach(Array(ShortcutModifiers.menuOrdered(toast.keys).enumerated()), id: \.offset) { _, key in
                HintGlassKey(key: key, height: 18, more: contrast == .increased)
              }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: KeycapView.spokenKeys(toast.keys)))
          } else {
            ContentKeyCapRow(keys: toast.keys, size: 20, style: .secondary, spacing: 3)
          }
        }
        .padding(.leading, 30)
        .e2eFrame("toast.keys.\(toast.id)")
      }

      if let action = toast.action {
        HStack(spacing: 16) {
          ToastActionPill(action: action) { app.toasts.performAction(id: toast.id) }
          if let secondary = toast.secondaryAction {
            ToastActionPill(action: secondary, secondary: true) { app.toasts.performSecondaryAction(id: toast.id) }
          }
        }
        .padding(.leading, 30)
        if !toast.moreActions.isEmpty {
          HStack(spacing: 16) {
            ForEach(Array(toast.moreActions.enumerated()), id: \.offset) { index, more in
              ToastActionPill(action: more, secondary: true, testID: "toast.moreAction.\(index)") {
                app.toasts.performMoreAction(id: toast.id, index: index)
              }
            }
          }
          .padding(.leading, 30)
        }
      }

      if let progress = toast.progress {
        ToastProgressBar(progress: progress)
          .padding(.top, 5)
      }
    }
    .padding(.top, 15)
    .padding(.horizontal, 18)
    .padding(.bottom, 15)
    .background { ToastCardBackground() }
    .allowsHitTesting(true)
    .accessibilityIdentifier("toast.\(toast.id)")
    .e2eFrame("toast.\(toast.id)")
  }
}

/// A toast's card: on the glass frame the update card's look, the frame's glass with the selected pages' emboss
/// (`EmbossedEdges`: the soft shadow down and right, outside the card only, and the thin light along the top and right
/// side); `ToastStack` leaves room for the shadow and casts none of its own. Else the frame colour with a hairline, and
/// `ToastStack`'s shadows after its clip (a shadow inside the clip was cut into a grey box). Rounded like the pages and
/// the update card (2026-10-28).
private struct ToastCardBackground: View {
  static let cornerRadius = Metrics.tabRowCornerRadius
  @Environment(Palette.self) private var palette
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
    if palette.glassFrame {
      FrameGlass(fill: palette.background, shape: shape, fillOpacity: palette.incognito ? InkGlass.glassFillOpacity : nil)
        .embossed(cornerRadius: Self.cornerRadius)
    } else {
      shape.fill(palette.background)
        .overlay(shape.strokeBorder(Color.primary.opacity(0.3), lineWidth: 0.5))
    }
  }
}

/// Main action pill: accent title + arrow, or key caps when `shortcutHint` is set ("Undo ⌘Z"), or the title alone
/// (`plain`). A toast's second action: its title alone in the secondary colour.
private struct ToastActionPill: View {
  let action: Toast.Action
  var secondary = false
  /// The pill's accessibility id and E2E frame (default: `toast.action` / `toast.secondaryAction`).
  var testID: String? = nil
  let perform: () -> Void
  @Environment(Palette.self) private var palette

  var body: some View {
    Button(action: perform) {
      HStack(spacing: 4) {
        Text(action.title)
          .font(.system(size: 12, weight: .semibold, design: .rounded))
        if secondary || action.plain {
          EmptyView()
        } else if action.shortcutHint.isEmpty {
          Image(systemName: "arrow.right")
            .font(.system(size: 12, weight: .semibold))
        } else {
          ContentKeyCapRow(keys: action.shortcutHint, size: 18, style: .text)
        }
      }
      .foregroundStyle(secondary ? AnyShapeStyle(.secondary) : AnyShapeStyle(palette.accent))
      // A plain button takes clicks only on what it draws: the gap between the title and the key caps went through.
      .contentShape(Rectangle())
    }
    .buttonStyle(.dewPlain)
    .accessibilityIdentifier(testID ?? (secondary ? "toast.secondaryAction" : "toast.action"))
    .e2eFrame(testID ?? (secondary ? "toast.secondaryAction" : "toast.action"))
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

extension View {
  /// Marks something to click at a chat's bottom (its composer, the suggestion chips above it): the window's toasts sit
  /// above it, not over it (`ToastPlacement`). Marks under one `toastKeepsClearArea` are one area.
  func toastKeepsClear() -> some View { modifier(ToastKeepsClear()) }

  /// The marks inside are one area a toast keeps clear of (a chat's composer and its chips: their union).
  func toastKeepsClearArea(_ group: String) -> some View { environment(\.toastKeepsClearGroup, group) }
}

extension EnvironmentValues {
  /// The area `toastKeepsClear` marks belong to (`toastKeepsClearArea`); nil: each on its own.
  @Entry var toastKeepsClearGroup: String? = nil
}

private struct ToastKeepsClear: ViewModifier {
  @Environment(AppState.self) private var app
  @Environment(\.toastKeepsClearGroup) private var group
  @State private var id = UUID()

  func body(content: Content) -> some View {
    content
      .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
        let avoid = ToastPlacement.Avoid(frame: frame, group: group)
        if app.toastAvoids[id] != avoid { app.toastAvoids[id] = avoid }
      }
      .onDisappear { app.toastAvoids[id] = nil }
  }
}
