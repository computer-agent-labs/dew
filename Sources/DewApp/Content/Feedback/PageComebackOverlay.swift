import AppKit
import ImageIO
import DewCore
import SwiftUI

/// A page freed to save memory, coming back (the "Light sweep" design, 2026-10-30): its last
/// picture shows at once, sharp, at the size it was taken from the page's top-left corner, with the sidebar's slow sweep
/// of light passing over it (the design's: the picture at 55 % over the page's own background, a band at full strength
/// at 115°, crossing in 1.25 s, again and again) until the live page has painted (`PageComebacks`); then it fades out
/// in 0.2 s, so a fast comeback just ends the sweep. Only when the picture is as wide as the page is now (a window
/// resized meanwhile lays the page out anew). Clicks and scrolls go to the page underneath and end the comeback at once.
/// It's a Dew view over the page's view: the top colour's sampler reads the page's own surface, never this.
struct PageComebackOverlay: View {
  let tab: BrowserTab
  /// The page's view's frame (it may reach under a floating top bar): the picture is of all of it.
  let contentFrame: CGRect
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  var body: some View {
    // Only the pictured page (a navigation elsewhere ends the comeback, `PageComebacks`), as wide as the page is now,
    // and taken in the cookie jar the page uses now (checked again here: this draws before the runtime hears it's shown).
    // Never while the page has a card of its own (stuck, crashed, reloading after one): that card wins.
    if let comeback = tab.liveState.comeback, tab.liveState.trouble == nil, app.runtime.comebacks.fits(comeback, tab),
       abs(comeback.pointSize.width - contentFrame.width) <= 2 {
      ComebackPictureView(comeback: comeback, backing: comeback.background?.nsColor ?? NSColor(palette.background),
                          sweeps: AnimationPolicy.app.enabled,
                          touched: { [weak tab, weak app] in if let tab { app?.runtime.comebacks.pageTouched(tab) } })
        .frame(width: max(0, contentFrame.width), height: max(0, contentFrame.height))
        .offset(x: contentFrame.minX, y: contentFrame.minY)
        .opacity(comeback.phase == .live ? 0 : 1)
        .animation(AnimationPolicy.app(.easeOut(duration: 0.2)), value: comeback.phase)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
  }
}

/// The picture and its sweep in Core Animation layers: the sweep runs in the render server, never on the main thread
/// (which runs Chromium's UI thread too, busy with the page's reload).
private struct ComebackPictureView: NSViewRepresentable {
  let comeback: PageComeback
  let backing: NSColor
  let sweeps: Bool
  let touched: @MainActor () -> Void

  func makeNSView(context: Context) -> ComebackPictureNSView { ComebackPictureNSView() }

  func updateNSView(_ view: ComebackPictureNSView, context: Context) {
    view.touched = touched
    view.show(comeback, backing: backing, sweeps: sweeps)
  }

  static func dismantleNSView(_ view: ComebackPictureNSView, coordinator: ()) {
    view.stopWatching()
  }
}
