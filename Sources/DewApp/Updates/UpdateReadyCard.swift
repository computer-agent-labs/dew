import DewCore
import SwiftUI

/// "Update ready  [↑]" under the pages, at the sidebar's bottom (`TabColumnView`, the design, 2026-10-14; icon
/// 2026-10-30) while a downloaded update waits for a restart. The icon plays when the card appears and when the pointer
/// enters it (`UpdateReadyIcon`). It stays until the restart instead of popping up; the button installs the update and
/// relaunches (`AppUpdater.restartToUpdate`). Quitting installs it too. Glass like the frame it sits on. The button is
/// an arrow up in the theme's accent with no words, on an embossed glass circle tinted with that accent; its tooltip
/// says what it does.
struct UpdateReadyCard: View {
  let version: String
  /// Dew Agent's chats with a run going: the button's tooltip says they stop.
  var dewAgentChats = 0
  let restart: () -> Void
  @Environment(Palette.self) private var palette
  @State private var hovering = false
  @State private var iconPlays = 0
  @State private var iconLead = 0.0

  /// The arrow button's side, the old "Restart now" pill's height.
  static let buttonSize: CGFloat = 24
  static let height: CGFloat = 41

  var body: some View {
    // the design is 13 pt at 272 pt wide. The sidebar can be 210 to 350 pt wide (pages 142 to 282 pt), so narrower
    // ones get 12 pt and a tighter inset, and the narrowest (142 pt) words that shrink a little to stay in the column.
    ViewThatFits(in: .horizontal) {
      row(size: 13, inset: 12)
      row(size: 12, inset: 9)
      row(size: 12, inset: 9, shrinks: true)
    }
    .background { EmbossedCardBackground() }
    // Restart now's tooltip goes above the whole card, not over its "Update ready".
    .dewToolTipLane()
    .onAppear {
      // After the card's own entrance (about 0.3 s).
      iconLead = 0.45
      iconPlays += 1
    }
    // Pointer action: none — the hover look
    .onHover { entered in
      guard entered else { return }
      iconLead = 0
      iconPlays += 1
    }
    .transition(.move(edge: .bottom).combined(with: .opacity))
    .accessibilityIdentifier("sidebar.updateReady")
    .e2eFrame("sidebar.updateReady")
  }

  private func row(size: CGFloat, inset: CGFloat, shrinks: Bool = false) -> some View {
    HStack(spacing: 0) {
      label(size: size, shrinks: shrinks)
      Spacer(minLength: 6)
      restartButton
    }
    // The button sits as far from the right edge as from the top and bottom.
    .padding(.leading, inset)
    .padding(.trailing, (Self.height - Self.buttonSize) / 2)
    .frame(height: Self.height)
  }

  private func label(size: CGFloat, shrinks: Bool) -> some View {
    HStack(spacing: 6) {
      UpdateReadyIcon(play: iconPlays, lead: iconLead)
      Text("Update ready").foregroundStyle(Color.primary.opacity(0.8))
        .minimumScaleFactor(shrinks ? 0.8 : 1)
    }
    .font(.system(size: size))
    .lineLimit(1)
    .fixedSize(horizontal: !shrinks, vertical: true)
  }

  private var restartButton: some View {
    Button(action: restart) {
      Image(systemName: "arrow.up")
        .font(.system(size: 12, weight: .bold))
        .foregroundStyle(palette.accent)
        .frame(width: Self.buttonSize, height: Self.buttonSize)
        .background { EmbossedGlassCircle(hovering: hovering) }
        .contentShape(Circle())
    }
    .buttonStyle(.dewPlain)
    // Pointer action: none — the hover look
    .onHover { hovering = $0 }
    .dewToolTip([DewToolTip(["Restart to get version \(version).", AlertCatalogue.dewAgentStops(dewAgentChats)].compactMap { $0 }.joined(separator: " "))],
                side: .above)
    .accessibilityLabel("Restart now")
    .accessibilityIdentifier("sidebar.updateReady.restart")
    .e2eFrame("sidebar.updateReady.restart")
  }
}

/// The arrow button's circle, in the card's own look: the frame's glass with the applets' emboss (`EmbossedEdges`),
/// else the applet tiles' light chip, washed with the theme's accent. Hovered, a little more light on it.
private struct EmbossedGlassCircle: View {
  let hovering: Bool
  @Environment(Palette.self) private var palette
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let dark = colorScheme == .dark
    ZStack {
      if palette.glassFrame {
        FrameGlass(fill: palette.background, shape: Circle(), fillOpacity: palette.incognito ? InkGlass.glassFillOpacity : nil)
          .environment(\.maxGlassOverDesktop, true)   // on the frame: clear over wallpaper glass (MaxGlassWallpaper)
      } else {
        Circle().fill(Color.white.opacity(dark ? 0.06 : 0.42))
      }
      // A wash of the theme's accent on the glass.
      Circle().fill(palette.accent.opacity(0.22))
      Circle().fill(Color.white.opacity(hovering ? (dark ? 0.08 : 0.3) : 0))
    }
    .embossed(cornerRadius: UpdateReadyCard.buttonSize / 2)
  }
}
