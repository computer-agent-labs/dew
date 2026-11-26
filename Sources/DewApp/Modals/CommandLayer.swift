import DewCore
import SwiftUI

/// The main window's command modal layer (⌘K, Lazy Search, the ⌘T card, the command system's alerts and sheets) in its
/// own `NSHostingView`, over the window's root view, with the inactive window's dim on top.
///
/// The command bar re-renders on every keystroke. Hosted by a representable in the root (`CommandModalLayerHost`), its
/// hosting view was made during the root's update, and SwiftUI tied it to the root's layout: every update of the bar
/// laid out the whole shell too (the toast layer's finding). This one is made by the window's controller, outside
/// any SwiftUI update, and sits beside the root in the window's frame view, so the bar's updates stay in it. The look is
/// the same: above everything the root draws (a Peek, the theme picker, an extension's pop-up), under the toasts' layer;
/// and the inactive window's dim, drawn on top of the root before, is drawn here, so it still covers the command modals
/// (it moved with them, on the same curve). Clicks and hover pass through while no command modal shows; the "what's
/// under the pointer" checks hit-test from the frame view, as a click goes.
/// `DEW_COMMAND_LAYER_IN_ROOT=1` keeps the layer and the dim in the root (`AppState.commandLayerInRoot`).
@MainActor
enum CommandLayer {
  /// Puts the command layer right above `anchor` (or `content`, the window's root hosting view) in its frame view,
  /// on `content`'s frame: under the toast layer when there is one (`ToastLayer.install`).
  static func install(above content: NSView, relativeTo anchor: NSView? = nil, app: AppState) -> CommandLayerHostingView? {
    guard !AppState.commandLayerInRoot, let frameView = content.superview else { return nil }
    let host = CommandLayerHostingView(rootView: CommandLayerRoot(app: app))
    host.sizingOptions = []
    host.safeAreaRegions = []
    host.receivesEvents = { [weak app] in
      guard let app, !app.requiresSignIn, app.isActiveWindow, let system = app.commandSystem else { return false }
      return system.env.recentPages.isVisible || CommandModalLayer.showsContent(system.env.modals)
    }
    host.frame = content.frame
    host.autoresizingMask = [.width, .height]
    host.identifier = .dewLayerOverContent
    frameView.addSubview(host, positioned: .above, relativeTo: anchor ?? content)
    app.commandLayerView = host
    return host
  }
}

/// The command layer's root view: what the root drew for the command modals (the active window's, not on the sign-in
/// card), with the environment the root gave them (the window's state, palette, colour scheme, animation policy, the
/// wallpaper state its glass reads, screenshot runs' active look), then the inactive window's dim.
struct CommandLayerRoot: View {
  let app: AppState

  var body: some View {
    ZStack(alignment: .topLeading) {
      if !app.requiresSignIn, app.isActiveWindow, let commands = app.commandSystem {
        CommandLayerModalContainer(app: app, commands: commands)
          // Over the shell's own modals (Lazy Search opened over Peek): its tooltips show while one of those is up.
          .dewToolTipLayer(.modal)
      }
      WindowDimInCommandLayer(app: app)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    // The window's state, as the root gives its views: the sign-in card reads it (a link that switches accounts says the
    // downloads in progress will stop).
    .environment(app)
    .environment(app.palette)
    .environment(\.colorScheme, app.showsWelcomeCard ? app.palette.signInColorScheme : app.palette.resolvedColorScheme)
    .sidebarAnimationPolicy(app)
    .maxGlassHostState(app.maxGlassHost)   // the window's wallpaper state, which the root's environment gives its glass
    .e2eAppearsActive()   // screenshot runs draw the command modals as in front, as the root's views
    .ignoresSafeArea()
  }
}

/// Freezes `windowSize` passed to `CommandModalLayer` while no command modal or Recent Pages switcher is visible so
/// live window resizes do not re-evaluate or relayout the hidden kept command bar (`KeptCommandBar`).
private struct CommandLayerModalContainer: View {
  let app: AppState
  let commands: CommandSystem
  @State private var keptSize = KeptWindowSize()

  var body: some View {
    GeometryReader { proxy in
      let active = commands.env.recentPages.isVisible || CommandModalLayer.showsContent(commands.env.modals)
      let size = resolvedSize(proxy.size, active: active)
      CommandLayerModalSlice(system: commands, windowSize: size, topBarHeight: topBarHeight(active: active))
        .equatable()
        .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
    }
  }

  private func resolvedSize(_ live: CGSize, active: Bool) -> CGSize {
    if active || keptSize.size == .zero {
      keptSize.size = live
      return live
    }
    return keptSize.size
  }

  /// The top bar's bottom, as the root lays it out (`ShellGeometry.topBar.maxY`): depends only on the top bar's fixed
  /// height and full-screen menu-bar shift, so reading it never subscribes the command layer to sidebar or side-panel
  /// geometry changes. Returns the resting height while closed so the kept command bar doesn't relayout 48 pt on open/close.
  private func topBarHeight(active: Bool) -> CGFloat {
    guard active, CommandModalLayer.showsContent(commands.env.modals) else { return ShellGeometry.topBarHeight }
    let hasNotch = (app.window?.screen ?? NSScreen.main)?.safeAreaInsets.top ?? 0 > 0
    return ShellGeometry.topBarHeight + app.layout.shiftTopBarAmount(hasNotch: hasNotch)
  }
}

@MainActor
private final class KeptWindowSize {
  var size: CGSize = .zero
}

private struct CommandLayerModalSlice: View, Equatable {
  let system: CommandSystem
  let windowSize: CGSize
  let topBarHeight: CGFloat

  nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.system === rhs.system && lhs.windowSize == rhs.windowSize && lhs.topBarHeight == rhs.topBarHeight
  }

  var body: some View {
    CommandModalLayer(system: system, windowSize: windowSize, topBarHeight: topBarHeight)
  }
}

/// The inactive window's dim, over the whole window, fading with its key state (easeInOut 0.2 s, the root's curve for it).
struct WindowDimInCommandLayer: View {
  let app: AppState

  var body: some View {
    ZStack {
      if app.showsInactiveDim {
        Color(white: 0.37).opacity(0.12)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .allowsHitTesting(false)
    .animationWrapper(.easeInOut(duration: 0.2), value: app.showsInactiveDim)
  }
}

/// `CommandLayer`'s hosting view: passes clicks and hover through to the window's content while no command modal shows.
final class CommandLayerHostingView: NSHostingView<CommandLayerRoot> {
  var receivesEvents: () -> Bool = { false }

  /// Counted with the root's layer's (`CommandModalHostingView.layouts`, `layoutMs`): the command layer's layout passes
  /// in either arm (perf harness, E2E counters).
  override func layout() {
    let t0 = CACurrentMediaTime()
    super.layout()
    CommandModalHostingView.layouts += 1
    CommandModalHostingView.layoutMs += (CACurrentMediaTime() - t0) * 1000
  }

  private var scroll = ScrollHitMemory()

  /// The max glass twin, as `CommandModalHostingView.isOpaque`: in a window lying opaque over its desktop picture, the
  /// command layer's host reports itself opaque, so a close's redraw stops at it instead of reaching the window frame;
  /// `nomodalopaque` turns it off, `modalopaque` on everywhere. Its layer stays non-opaque, so nothing turns black.
  override var isOpaque: Bool {
    MaxGlass.tests.contains("modalopaque")
      || (MaxGlassWallpaperView.liesOpaque(window) && !MaxGlass.tests.contains("nomodalopaque"))
      || super.isOpaque
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    guard receivesEvents() else { return nil }
    return scroll.hitTest(point, in: self) { super.hitTest($0) }
  }
}

extension NSUserInterfaceItemIdentifier {
  /// Dew's layers beside the window's content view in its frame view (`CommandLayer`, `ToastLayer`, the modal layer):
  /// the engine asks them, not AppKit's title bar, what a page's mouse event is over (`HitOverContentView` in
  /// DewBrowser.mm, which reads this name).
  static let dewLayerOverContent = NSUserInterfaceItemIdentifier("dew.layerOverContent")
}
