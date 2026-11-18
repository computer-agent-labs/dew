import DewCore
import SwiftUI

/// Over a page that stopped working (`TabLiveState.trouble`; picks 2026-10-30 on the design page
/// `design/chromium-fixes-2026-10-29`, tabs 2 and 3). Only that page frosts over, with the frame's frost (`PageFrost`;
/// before macOS 26 a within-window blur), and a small glass card on it (`PanelGlass`, 264 wide, r14): the sidebar and
/// the other pages keep working.
/// - Stuck (2B "Frozen glass"): the page as it froze, frosted. "This page isn't responding", Reload and Wait.
/// - Crashed (3B "Last view, frosted"): the page's last picture behind the frost. "This page crashed" / "Reload to bring
///   it back.", Reload; soon after a reload, "It crashed again" / "Reloading didn't help this time.", Reload and Go Back.
///   Without a picture of the page (3A): the error page's look on the page's background, with the 😵 emoji.
/// - Reloading: the frost (or the plain background) without a card, until the page is in.
///
/// The frost is Dew's own view over the page's view, never in the page's pixels: the top colour's captures (Magic,
/// the unified top bar) read the page's own surface and never see it. It starts under the card's toolbar band.
struct PageTroubleOverlay: View {
  let tab: BrowserTab
  /// The page's view in this container (the picture is drawn where the page was).
  let contentFrame: CGRect
  /// The card's toolbar band: the frost starts below it.
  var topInset: CGFloat = 0

  var body: some View {
    ZStack(alignment: .topLeading) {
      if let trouble = tab.liveState.trouble {
        PageTroubleCover(tab: tab, trouble: trouble, contentFrame: contentFrame, topInset: topInset)
          .transition(.opacity)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    // A page that works never has anything of this in its way, even while the cover fades out.
    .allowsHitTesting(tab.liveState.trouble != nil)
    .animationWrapper(.easeOut(duration: 0.18), value: tab.liveState.trouble)
  }
}

private struct PageTroubleCover: View {
  let tab: BrowserTab
  let trouble: PageTrouble
  let contentFrame: CGRect
  let topInset: CGFloat
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  private var picture: CGImage? { tab.liveState.troublePicture }
  /// No picture of the crashed page: the error page's look (3A) instead of frost.
  private var plain: Bool { picture == nil && trouble != .notResponding }

  var body: some View {
    ZStack(alignment: .topLeading) {
      if let picture, trouble != .notResponding {
        Image(decorative: picture, scale: 1)
          .resizable()
          .aspectRatio(contentMode: .fill)
          .frame(width: max(0, contentFrame.width), height: max(0, contentFrame.height), alignment: .top)
          .clipped()
          .offset(x: contentFrame.minX, y: contentFrame.minY)
          .allowsHitTesting(false)
      }
      ZStack {
        if plain {
          palette.background
        } else {
          PageTroubleFrost()
        }
        card
      }
      .padding(.top, topInset)
      // Clicks and scrolling stop at the frost (a filled shape), the page under it can't take them (stuck) or has
      // nothing (crashed). No tap gesture of its own: one there kept the card's buttons from firing.
    }
    .accessibilityIdentifier("content.pageTrouble")
    .e2eFrame("content.pageTrouble.\(tab.id.uuidString)")
  }

  @ViewBuilder
  private var card: some View {
    switch trouble {
    case .notResponding:
      PageTroubleCard(tabID: tab.id, title: "This page isn’t responding", text: nil, secondary: "Wait",
                      reload: { app.runtime.reloadUnresponsivePage(tab) },
                      other: { app.runtime.waitForUnresponsivePage(tab) })
    case .crashed(let again):
      let goBack = again && app.runtime.canGoBack(tab)
      let title = again ? "It crashed again" : "This page crashed"
      let text = again ? "Reloading didn’t help this time." : "Reload to bring it back."
      if plain {
        CrashedPageFallback(tabID: tab.id, again: again, title: title, text: text, goBack: goBack, sideView: tab.displayInSideView,
                            reload: { app.runtime.reload(tab) }, back: { app.runtime.goBack(tab) })
      } else {
        PageTroubleCard(tabID: tab.id, title: title, text: text, secondary: goBack ? "Go Back" : nil,
                        reload: { app.runtime.reload(tab) }, other: { app.runtime.goBack(tab) })
      }
    case .reloading:
      EmptyView()
    }
  }
}

/// The frame's frost over the page (`PageFrost`); before macOS 26, a within-window blur with the frame's colour.
private struct PageTroubleFrost: View {
  @Environment(Palette.self) private var palette

  var body: some View {
    if LiquidGlass.isAvailable {
      PageFrost()
    } else {
      ZStack {
        GlassEffect(blendingMode: .withinWindow, toned: false, blurRadius: 30)
        palette.background.opacity(0.6)
      }
    }
  }
}

/// The card on the frost (design 2B / 3B): 264 wide, padding 20 / 18 / 18, r14 panel glass; the title 15 semibold, the
/// text 13 secondary; Reload (main, with the reload icon) and the other action (cancel) side by side, 8 apart.
private struct PageTroubleCard: View {
  let tabID: UUID
  let title: String
  let text: String?
  /// The cancel-style button's title (Wait, Go Back); nil: Reload alone.
  let secondary: String?
  let reload: () -> Void
  let other: () -> Void

  var body: some View {
    VStack(spacing: 0) {
      Text(title)
        .font(.system(size: 15, weight: .semibold))
        .foregroundStyle(.primary)
      if let text {
        Text(text)
          .font(.system(size: 13))
          .foregroundStyle(.secondary)
          .padding(.top, 5)
      }
      HStack(spacing: 8) {
        Button(action: reload) {
          HStack(spacing: 5) {
            Image(systemName: "arrow.clockwise").font(.system(size: 12, weight: .semibold))
            Text("Reload")
          }
        }
        .buttonStyle(ActionButtonStyle(.mainAction))
        .accessibilityIdentifier("pageTrouble.reload")
        .e2eFrame("pageTrouble.reload.\(tabID.uuidString)")
        if let secondary {
          let name = secondary == "Wait" ? "wait" : "goBack"
          Button(secondary, action: other)
            .buttonStyle(ActionButtonStyle(.cancelAction))
            .accessibilityIdentifier("pageTrouble.\(name)")
            .e2eFrame("pageTrouble.\(name).\(tabID.uuidString)")
        }
      }
      .padding(.top, 16)
    }
    .multilineTextAlignment(.center)
    .lineLimit(2)
    .padding(.top, 20)
    .padding(.horizontal, 18)
    .padding(.bottom, 18)
    .frame(width: 264)
    .background(PanelGlass(cornerRadius: 14))
    .glassPanelShadow()
    // A little above the middle, as on the design page.
    .offset(y: -20)
  }
}

/// No picture of the crashed page (design 3A): the error page's look (`ErrorPageView`) on the page's background.
private struct CrashedPageFallback: View {
  let tabID: UUID
  let again: Bool
  let title: String
  let text: String
  let goBack: Bool
  let sideView: Bool
  let reload: () -> Void
  let back: () -> Void

  var body: some View {
    VStack(spacing: 25) {
      ContentIconPrime(icon: .icon(again ? "😵‍💫" : "😵"), font: .system(size: 50).bold(), size: 55)
      VStack(spacing: 10) {
        Text(title)
          .font(.system(size: 28, weight: .bold))
        Text(text)
          .foregroundStyle(.secondary)
          .font(.title3.weight(.light))
      }
      .multilineTextAlignment(.center)
      HStack(spacing: 8) {
        ContentNavigationButton(title: "Reload", style: sideView ? .mainAlt : .main, fillSpace: false, action: reload)
          .accessibilityIdentifier("pageTrouble.reload")
          .e2eFrame("pageTrouble.reload.\(tabID.uuidString)")
        if goBack {
          QuietNavigationButton(title: "Go Back", action: back)
            .accessibilityIdentifier("pageTrouble.goBack")
            .e2eFrame("pageTrouble.goBack.\(tabID.uuidString)")
        }
      }
      .padding(.top, 10)
    }
    .padding(10)
  }
}

/// `ContentNavigationButton`'s metrics (12 pt medium, padding 8, r7) in the quiet colours of a cancel action: the page
/// background one step darker, secondary text (design 3A's Go Back).
private struct QuietNavigationButton: View {
  let title: String
  let action: () -> Void
  @Environment(Palette.self) private var palette
  @State private var hovered = false

  var body: some View {
    Button(action: action) {
      Text(title)
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(Color.secondary.opacity(0.7))
        .lineLimit(1)
        .padding(8)
        .contentShape(Rectangle())
        .background(palette.background.highlighted(hovered ? .mild : .low))
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
    .buttonStyle(ContentBouncyPrimitiveButtonStyle(scale: 0.98, delay: .milliseconds(150)))
    // Pointer action: none — the hover look
    .onHover { hovered = $0 }
  }
}
