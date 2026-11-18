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

final class ComebackPictureNSView: NSView {
  var touched: (@MainActor () -> Void)?
  private let picture = CALayer()
  private let sweep = CAGradientLayer()
  private weak var shown: PageComeback?
  private var sweeping = false
  private var monitor: Any?

  /// The design's light: the picture at 55 % with a band at full strength, at 115°, a third of the mask's width.
  static let dim: CGFloat = 0.55
  static let angle: CGFloat = 115
  static let duration: CFTimeInterval = 1.25

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.masksToBounds = true
    picture.contentsGravity = .resize
    picture.anchorPoint = .zero
    layer?.addSublayer(picture)
    let dim = NSColor.black.withAlphaComponent(Self.dim).cgColor
    sweep.colors = [dim, dim, NSColor.black.cgColor, dim, dim]
    sweep.locations = [0, 0.4, 0.5, 0.6, 1]
    sweep.anchorPoint = .zero
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  func show(_ comeback: PageComeback, backing: NSColor, sweeps: Bool) {
    layer?.backgroundColor = backing.cgColor
    if shown !== comeback {
      shown = comeback
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      picture.contents = Self.image(for: comeback)
      CATransaction.commit()
      placePicture()
    }
    // The sweep runs on through the fade (taking it away would brighten the picture just as it goes).
    let wantsSweep = sweeps
    if wantsSweep != sweeping {
      sweeping = wantsSweep
      placeSweep()
    }
    if comeback.phase == .live { stopWatching() } else { watchInput() }
  }

  override func layout() {
    super.layout()
    placePicture()
    if sweeping { placeSweep() }
  }

  /// At the page's top-left corner, at the size it was taken (the layer's y goes up).
  private func placePicture() {
    guard let size = shown?.pointSize else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    picture.frame = CGRect(x: 0, y: bounds.height - size.height, width: size.width, height: size.height)
    CATransaction.commit()
  }

  /// The mask three times the picture's width, crossing it from left to right (the design's mask-position 100 % → 0 %).
  private func placeSweep() {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    sweep.removeAllAnimations()
    guard sweeping else {
      picture.mask = nil
      return
    }
    let size = picture.bounds.size
    let width = size.width * 3
    sweep.frame = CGRect(x: -2 * size.width, y: 0, width: width, height: size.height)
    // The gradient's line at 115° (CSS: 0° up, clockwise, y down) through the mask's centre, as long as CSS makes it;
    // the layer's y goes up.
    let radians = Self.angle * .pi / 180
    let direction = CGPoint(x: sin(radians), y: cos(radians))
    let length = abs(width * direction.x) + abs(size.height * direction.y)
    let half = CGPoint(x: direction.x * length / 2 / max(width, 1), y: direction.y * length / 2 / max(size.height, 1))
    sweep.startPoint = CGPoint(x: 0.5 - half.x, y: 0.5 - half.y)
    sweep.endPoint = CGPoint(x: 0.5 + half.x, y: 0.5 + half.y)
    picture.mask = sweep
    let move = CABasicAnimation(keyPath: "transform.translation.x")
    move.fromValue = 0
    move.toValue = 2 * size.width
    // motion: as designed — the light sweeps on (repeatCount ∞) until the page is back: a loop, not a move
    move.duration = Self.duration
    move.repeatCount = .infinity
    move.timingFunction = CAMediaTimingFunction(name: .linear)
    move.isRemovedOnCompletion = false
    sweep.add(move, forKey: "dew.comeback.sweep")
  }

  /// The JPEG decoded once per comeback (kept on it), on the main thread as it first shows: its first frame has it.
  private static func image(for comeback: PageComeback) -> CGImage? {
    if let image = comeback.image { return image }
    // Read from `PagePictures`, the bytes' one owner.
    guard let jpeg = comeback.jpeg, let source = CGImageSourceCreateWithData(jpeg as CFData, nil) else { return nil }
    let started = ProcessInfo.processInfo.systemUptime
    let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    lastDecodeMillis = (ProcessInfo.processInfo.systemUptime - started) * 1000
    comeback.image = image
    return image
  }

  /// How long the last picture took to decode (E2E reports it).
  @MainActor static var lastDecodeMillis: Double = 0

  // MARK: A click or scroll on the page

  private func watchInput() {
    guard monitor == nil else { return }
    // Pointer action: none — a click or scroll ends the page's picture
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]) { [weak self] event in
      if let self, event.window === self.window, self.window != nil,
         self.bounds.contains(self.convert(event.locationInWindow, from: nil)) {
        MainActor.assumeIsolated { self.touched?() }
      }
      return event
    }
  }

  func stopWatching() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil { stopWatching() }
  }
}
