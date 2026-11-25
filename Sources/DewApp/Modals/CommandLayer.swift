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
  /// Puts the command layer right above `content` (the window's root hosting view) in its frame view, on its frame: under
  /// the toast layer when there is one (`ToastLayer.install`, which goes first).
  static func install(above content: NSView, app: AppState) -> CommandLayerHostingView? {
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
    frameView.addSubview(host, positioned: .above, relativeTo: content)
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
    GeometryReader { proxy in
      ZStack(alignment: .topLeading) {
        if !app.requiresSignIn, app.isActiveWindow, let commands = app.commandSystem {
          CommandModalLayer(system: commands, windowSize: proxy.size, topBarHeight: topBarHeight(commands, size: proxy.size))
            // Over the shell's own modals (Lazy Search opened over Peek): its tooltips show while one of those is up.
            .dewToolTipLayer(.modal)
        }
        WindowDimInCommandLayer(app: app)
      }
      .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
    }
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

  /// The top bar's bottom, as the root lays it out (modals sit below the top bar strip's laid-out height whether
  /// or not the URL row shows). Worked out only while a modal shows: the shell's geometry inputs (the sidebar's width
  /// as it's dragged, the window's) don't update the layer otherwise.
  private func topBarHeight(_ commands: CommandSystem, size: CGSize) -> CGFloat {
    guard CommandModalLayer.showsContent(commands.env.modals) else { return 0 }
    return ShellGeometry(ShellGeometry.Input(app: app, size: size)).topBar.maxY
  }
}

/// The inactive window's dim, over the whole window, fading with its key state (easeInOut 0.2 s, the root's curve for it).
struct WindowDimInCommandLayer: View {
  let app: AppState

  var body: some View {
    ZStack {
      if !app.isKeyWindow {
        Color(white: 0.37).opacity(0.12)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .allowsHitTesting(false)
    .animationWrapper(.easeInOut(duration: 0.2), value: app.isKeyWindow)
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
