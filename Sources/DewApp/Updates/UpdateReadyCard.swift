import DewCore
import SwiftUI

/// "Update ready  [Restart now]" under the pages, at the sidebar's bottom (`TabColumnView`, the design, 2026-10-14;
/// icon and button text 2026-10-30) while a downloaded update waits for a restart. The icon plays when the card appears and when the pointer
/// enters it (`UpdateReadyIcon`). It stays until the restart instead of popping up; the button installs the
/// update and relaunches (`AppUpdater.restartToUpdate`). Quitting installs it too. Glass like the frame it sits on; the
/// button in the browser's main-action colours (the theme's accent, the frame colour on it), like the modals' "Got it!".
struct UpdateReadyCard: View {
  let version: String
  let restart: () -> Void
  @Environment(Palette.self) private var palette
  @State private var hovering = false
  @State private var iconPlays = 0
  @State private var iconLead = 0.0

  var body: some View {
    // the design is 13 pt at 272 pt wide. The sidebar can be 210 to 350 pt wide (pages 142 to 282 pt), so narrower
    // ones get 12 pt, then the button under the text. The button always says "Restart now" (2026-10-31; it was "Update now").
    ViewThatFits(in: .horizontal) {
      row(size: 13, inset: 12, buttonPadding: 9)
      row(size: 12, inset: 9, buttonPadding: 8)
      VStack(alignment: .leading, spacing: 8) {
        label(size: 12)
        restartButton(size: 12, padding: 8, fullWidth: true)
      }
      .padding(10)
    }
    .background { EmbossedCardBackground() }
    // Restart now's tooltip goes above the whole card, not over its "Update ready".
    .dewToolTipLane()
    .onAppear {
      // After the card's own entrance (about 0.3 s).
      iconLead = 0.45
      iconPlays += 1
    }
    .onHover { entered in
      guard entered else { return }
      iconLead = 0
      iconPlays += 1
    }
    .transition(.move(edge: .bottom).combined(with: .opacity))
    .accessibilityIdentifier("sidebar.updateReady")
    .e2eFrame("sidebar.updateReady")
  }

  private func row(size: CGFloat, inset: CGFloat, buttonPadding: CGFloat) -> some View {
    HStack(spacing: 0) {
      label(size: size)
      Spacer(minLength: 6)
      restartButton(size: size, padding: buttonPadding, fullWidth: false)
    }
    .padding(.horizontal, inset)
    .frame(height: 41)
  }

  private func label(size: CGFloat) -> some View {
    HStack(spacing: 6) {
      UpdateReadyIcon(play: iconPlays, lead: iconLead)
      Text("Update ready").foregroundStyle(Color.primary.opacity(0.8))
    }
    .font(.system(size: size))
    .lineLimit(1)
    .fixedSize()
  }

  private func restartButton(size: CGFloat, padding: CGFloat, fullWidth: Bool) -> some View {
    let colors = ActionButtonStyle.colors(for: .mainAction, background: palette.background, accent: palette.accent)
    return Button(action: restart) {
      Text("Restart now")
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
    .dewToolTip([DewToolTip("Get version \(version)")], side: .above)
    .accessibilityIdentifier("sidebar.updateReady.restart")
    .e2eFrame("sidebar.updateReady.restart")
  }
}
