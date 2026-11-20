import AppKit
import DewCore
import SwiftUI

/// The guide on the import's folder panel (`ImportFolderPanel`: Safari's folders, a protected browser's data folder): the permission guide's strip (`PermissionGuideView`: its
/// card, accent arrow and "1 of 2" dots) in a window of its own, a child of the panel's, under its Authorize button with
/// the arrow at its right end, up at the button's centre. The panel is drawn by macOS's panel service, but its window is Dew's, so the strip moves with it
/// by itself; it's placed again when the panel resizes or moves, and goes inside the panel's bottom edge, pointing down,
/// when the screen has no room below. It follows the panel's appearance and goes with the panel, however that closes.
@MainActor
final class ImportFolderGuide {
  private let strip = PermissionGuidePanel()
  private weak var panel: NSWindow?
  private var observers: [NSObjectProtocol] = []
  private let line: String
  private let step: (index: Int, count: Int)?
  private let palette: Palette?

  /// `line`: what Authorize does ("Click **Authorize** to import your bookmarks and history").
  init(line: String, step: (index: Int, count: Int)?, palette: Palette?) {
    self.line = line
    self.step = step
    self.palette = palette
  }

  /// Docks under `panel` (once it's up).
  func show(on panel: NSWindow) {
    self.panel = panel
    strip.appearance = panel.effectiveAppearance
    strip.collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle]
    place()
    panel.addChildWindow(strip, ordered: .above)
    // A move takes the strip along by itself; placed again in case it now needs to go inside (or back below).
    for name in [NSWindow.didResizeNotification, NSWindow.didMoveNotification, NSWindow.didChangeScreenNotification] {
      observers.append(NotificationCenter.default.addObserver(forName: name, object: panel, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.place() }
      })
    }
  }

  /// Gone with the panel.
  func remove() {
    for observer in observers { NotificationCenter.default.removeObserver(observer) }
    observers = []
    panel?.removeChildWindow(strip)
    strip.orderOut(nil)
  }

  /// Gap between the panel and the strip below it; inset from the panel's edges.
  private static let gap: CGFloat = 10, inset: CGFloat = 8
  /// The panel's button row: a strip inside the panel sits just above it.
  private static let buttonRow: CGFloat = 56
  /// The Authorize button's centre, from the panel's right edge (macOS 26's open panel), and the arrow's, from the
  /// strip's (its padding and half its width): the arrow goes right under (or over) the button.
  private static let authorizeCentre: CGFloat = 65, arrowCentre: CGFloat = 14 + 11

  /// Under Authorize, a gap below the panel, the arrow under the button's centre; with no room on the screen below,
  /// inside the panel just above its buttons, pointing down at them. As wide as its line on one line, unless the panel
  /// is narrower.
  private func place() {
    guard let panel else { return }
    let maxWidth = panel.frame.width - 2 * Self.inset
    let visible = (panel.screen ?? NSScreen.main)?.visibleFrame
    let below = panel.frame.minY - Self.gap
    let down = visible.map { below - size(width: nil, pointsDown: false).height < $0.minY } ?? false
    var size = size(width: nil, pointsDown: down)
    if size.width > maxWidth { size = self.size(width: maxWidth, pointsDown: down) }
    let maxX = min(panel.frame.maxX - Self.authorizeCentre + Self.arrowCentre, panel.frame.maxX - Self.inset)
    let x = max(maxX - size.width, panel.frame.minX + Self.inset)
    let y = down ? panel.frame.minY + Self.buttonRow : below - size.height
    strip.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
  }

  /// The strip's size at `width` (nil: its line on one line), its view set up for it.
  private func size(width: CGFloat?, pointsDown: Bool) -> NSSize {
    let root = AnyView(ImportFolderGuideView(line: line, step: step, width: width, pointsDown: pointsDown).environment(palette))
    if let hosting = strip.contentView as? NSHostingView<AnyView> {
      hosting.rootView = root
    } else {
      let hosting = NSHostingView(rootView: root)
      // The guide places the window from the strip's own size (as `PermissionGuide` does).
      hosting.sizingOptions = [.intrinsicContentSize]
      strip.contentView = hosting
    }
    return strip.contentView?.fittingSize ?? .zero
  }
}

/// The strip's look (`PermissionGuideView`'s card): one line, the folder's step, and the accent arrow at Authorize on the
/// right. `width` nil: as wide as the line on one line.
struct ImportFolderGuideView: View {
  let line: String
  let step: (index: Int, count: Int)?
  let width: CGFloat?
  let pointsDown: Bool
  @Environment(Palette.self) private var palette: Palette?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let accent = palette?.accent ?? .accentMain
    let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
    HStack(alignment: .center, spacing: 9) {
      Text(.init(line))
        .font(.system(size: 13.5))
        .foregroundStyle(.primary)
        .fixedSize(horizontal: width == nil, vertical: true)
        .accessibilityIdentifier("importFolderGuide.line")
      Spacer(minLength: 6)
      if let step { StepDots(index: step.index, count: step.count, accent: accent) }
      NudgingArrow(accent: accent, reduceMotion: reduceMotion, pointsDown: pointsDown)
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 12)
    .frame(width: width, alignment: .leading)
    .background(shape.fill(Color(nsColor: .windowBackgroundColor)))
    .overlay(shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
    .clipShape(shape)
    .accessibilityIdentifier("importFolderGuide")
  }
}
