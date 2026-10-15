import DewCore
import SwiftUI

/// "✨ Update ready  [Restart to update]" under the pages (`TabColumnView`, the design, 2026-10-14) while a
/// downloaded update waits for a restart. It stays until the restart instead of popping up; the button installs the
/// update and relaunches (`AppUpdater.restartToUpdate`). Quitting installs it too. Glass like the frame it sits on; the
/// button in the browser's main-action colours (the theme's accent, the frame colour on it), like the modals' "Got it!".
struct UpdateReadyCard: View {
  let version: String
  let restart: () -> Void
  @Environment(Palette.self) private var palette
  @State private var hovering = false

  var body: some View {
    // the design is 13 pt at 272 pt wide. The sidebar can be 210 to 350 pt wide (pages 142 to 282 pt), so narrower
    // ones get 12 pt, then "Restart", then the button under the text.
    ViewThatFits(in: .horizontal) {
      row(size: 13, button: "Restart to update", inset: 12, buttonPadding: 9)
      row(size: 12, button: "Restart to update", inset: 9, buttonPadding: 8)
      row(size: 12, button: "Restart", inset: 10, buttonPadding: 9)
      VStack(alignment: .leading, spacing: 8) {
        label(size: 12)
        restartButton("Restart to update", size: 12, padding: 8, fullWidth: true)
      }
      .padding(10)
    }
    .background { CardBackground() }
    .transition(.move(edge: .bottom).combined(with: .opacity))
    .accessibilityIdentifier("sidebar.updateReady")
  }

  private func row(size: CGFloat, button: String, inset: CGFloat, buttonPadding: CGFloat) -> some View {
    HStack(spacing: 0) {
      label(size: size)
      Spacer(minLength: 6)
      restartButton(button, size: size, padding: buttonPadding, fullWidth: false)
    }
    .padding(.horizontal, inset)
    .frame(height: 41)
  }

  private func label(size: CGFloat) -> some View {
    HStack(spacing: 6) {
      Text("✨")
      Text("Update ready").foregroundStyle(Color.primary.opacity(0.8))
    }
    .font(.system(size: size))
    .lineLimit(1)
    .fixedSize()
  }

  private func restartButton(_ title: String, size: CGFloat, padding: CGFloat, fullWidth: Bool) -> some View {
    let colors = ActionButtonStyle.colors(for: .mainAction, background: palette.background, accent: palette.accent)
    return Button(action: restart) {
      Text(title)
        .font(.system(size: size, weight: .bold))
        .foregroundStyle(hovering ? colors.hoveredForeground : colors.foreground)
        .lineLimit(1)
        .minimumScaleFactor(fullWidth ? 0.75 : 1)
        .padding(.horizontal, padding)
        .frame(maxWidth: fullWidth ? .infinity : nil)
        .frame(height: 24)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
          .fill(hovering ? colors.hoveredBackground : colors.background))
        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
    .buttonStyle(.plain)
    .fixedSize(horizontal: !fullWidth, vertical: false)
    .onHover { hovering = $0 }
    .topBarToolTip([TopBarToolTip("Get version \(version)")], placement: .above)
    .accessibilityIdentifier("sidebar.updateReady.restart")
    .e2eFrame("sidebar.updateReady.restart")
  }
}

/// The frame's glass on a glass frame (the new glass design), else the applet tiles' light chip; with
/// the applets' and selected pages' emboss (`EmbossedEdges`: the soft shadow down and right, the thin light along the top
/// and right side).
private struct CardBackground: View {
  @Environment(Palette.self) private var palette
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: Metrics.tabRowCornerRadius, style: .continuous)
    Group {
      if palette.glassFrame {
        FrameGlass(fill: palette.background, shape: shape, fillOpacity: palette.incognito ? InkGlass.glassFillOpacity : nil)
      } else {
        shape.fill(Color.white.opacity(colorScheme == .dark ? 0.06 : 0.42))
      }
    }
    .embossed()
  }
}
