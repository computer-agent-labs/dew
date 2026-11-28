import AppKit
import DewCore
import SwiftUI

/// The overlay over a window's content: never hit by the pointer, never first responder, so the window's focus and pages
/// stay as they are (nothing is resized or reloaded under it).
final class MissionControlOverlayView: NSView {
  private let hosting: NSHostingView<MissionControlOverlayContent>
  private var fadingOut = false
  /// The window's blur goes on and off with this view (`MissionControlOverlayInfo.setBlur`).
  private let setBlur: (Bool) -> Void

  init(info: MissionControlOverlayInfo, lines: MissionControlOverlayLines, cornerRadius: CGFloat) {
    hosting = NSHostingView(rootView: MissionControlOverlayContent(info: info, lines: lines))
    hosting.sizingOptions = []
    setBlur = info.setBlur
    super.init(frame: .zero)
    self.lines = lines
    wantsLayer = true
    layer?.cornerRadius = cornerRadius
    layer?.cornerCurve = WindowCorners.layerCurve
    layer?.masksToBounds = true
    alphaValue = 0
    hosting.frame = bounds
    hosting.autoresizingMask = [.width, .height]
    addSubview(hosting)
    setAccessibilityElement(false)
    setAccessibilityHidden(true)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  /// What it says now (E2E).
  private(set) var lines = MissionControlOverlayLines(workspaceTitle: nil)

  func update(info: MissionControlOverlayInfo, lines: MissionControlOverlayLines) {
    self.lines = lines
    hosting.rootView = MissionControlOverlayContent(info: info, lines: lines)
  }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override var acceptsFirstResponder: Bool { false }

  private static var animates: Bool { !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

  func fadeIn() {
    fadingOut = false
    setBlur(true)
    guard Self.animates else { alphaValue = 1; return }
    NSAnimationContext.runAnimationGroup { context in
      context.duration = Motion.duration(0.15)
      animator().alphaValue = 1
    }
  }

  func fadeOutAndRemove(animated: Bool) {
    fadingOut = true
    setBlur(false)
    guard animated, Self.animates else { removeFromSuperview(); return }
    NSAnimationContext.runAnimationGroup({ context in
      context.duration = Motion.duration(0.12)
      animator().alphaValue = 0
    }, completionHandler: { [weak self] in
      MainActor.assumeIsolated {
        guard let self, self.fadingOut else { return }
        self.removeFromSuperview()
      }
    })
  }
}

/// Dew's icon (the one picked for the Dock), "Dew is here", and with more than one Dew window shown, the window's
/// workspace, on a see-through card in the window's frame colour; the page stays visible around it, lightly blurred
/// under a faint wash.
/// Sized for a thumbnail (`MissionControlOverlayMetrics`), in the window's light or dark.
struct MissionControlOverlayContent: View {
  let info: MissionControlOverlayInfo
  let lines: MissionControlOverlayLines

  var body: some View {
    GeometryReader { geometry in
      let m = MissionControlOverlayMetrics(windowSize: geometry.size)
      let card = RoundedRectangle(cornerRadius: m.cardRadius, style: .continuous)
      ZStack {
        // A faint wash over the (lightly blurred) window: the page stays recognisable, the card stands out.
        info.palette.background.opacity(MissionControlOverlayMetrics.washOpacity)

        VStack(spacing: m.spacing) {
          Image(nsImage: NSApp.applicationIconImage)
            .resizable()
            .interpolation(.high)
            .frame(width: m.iconSide, height: m.iconSide)
          Text(MissionControlOverlayLines.title)
            .font(.system(size: m.titleSize, weight: .semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.5)
          if let title = lines.workspaceTitle, let workspace = info.workspace {
            HStack(spacing: m.workspaceSize * 0.3) {
              WorkspaceIconOrGlyph(workspace: workspace, glyphSize: m.workspaceSize * 0.85 * 4 / 3) {
                SidebarIconView(icon: workspace.workspaceIcon, font: .system(size: m.workspaceSize * 0.85),
                                size: m.workspaceSize, imageCornerRadius: m.workspaceSize * 0.2)
              }
              Text(title)
                .font(.system(size: m.workspaceSize, weight: .medium))
                .lineLimit(1)
                .truncationMode(.tail)
            }
            .foregroundStyle(Color.primary.opacity(0.8))
          }
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, m.cardPaddingH)
        .padding(.vertical, m.cardPaddingV)
        .background {
          card.fill(info.palette.background.opacity(MissionControlOverlayMetrics.cardOpacity))
            .overlay(card.strokeBorder(Color.primary.opacity(0.1), lineWidth: 1))
            .shadow(color: .black.opacity(0.2), radius: m.iconSide * 0.12, y: m.iconSide * 0.03)
        }
        .padding(m.spacing)
      }
      .frame(width: geometry.size.width, height: geometry.size.height)
    }
    .environment(\.faviconLoader, FaviconLoader.shared)
    .environment(\.colorScheme, info.palette.resolvedColorScheme)
    .ignoresSafeArea()
  }
}


/// The light blur over a window's content while Mission Control shows its overlay, in the window's own SwiftUI root, over
/// the pages: Liquid Glass at `MissionControlOverlayMetrics.blurStrength` (what the frost over a stuck page uses,
/// `PageFrost`), from macOS 26. Before 26 there's no blur, only the card and its wash: the within-window blur there is
/// the kind that only tints Chromium's page (a milky film). A within-window material on
/// 26+ and a Core Image background filter only tinted the page too (Chromium draws it in its GPU process, in a layer they
/// can't sample); on the frame view, with the card, nothing blurs at all. Part of the window's rendering, so the
/// thumbnail shows it.
struct MissionControlBlurLayer: View {
  /// Read here, not by the window's root: turning the blur on or off redraws this layer, not the whole shell.
  let shown: () -> Bool

  var body: some View {
    let on = shown() && LiquidGlass.isAvailable
    ZStack {
      if on {
        Rectangle().fill(Color.clear).liquidGlass(in: Rectangle())
          .opacity(MissionControlOverlayMetrics.blurStrength)
          .transition(.opacity)
      }
    }
    .allowsHitTesting(false)
    .animationWrapper(.easeInOut(duration: 0.15), value: on)
  }
}
