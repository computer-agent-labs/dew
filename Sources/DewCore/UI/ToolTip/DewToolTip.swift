import AppKit
import SwiftUI

// Dew's tooltip: a small bubble in the frame's glass with the page rows' emboss and corner, next to its control, with
// no pointer. Every tooltip in the app is one (the menu bar item keeps macOS's, and a web page's own are the page's).
// Before: a popover tooltip with a tip (`TopBarToolTip`, in the app module) on about 30 controls, and macOS's
// yellow `.help` tooltip on about 60.
//
// It shows in a click-through child window of its own (`DewToolTipWindow`), 0.3 s after the pointer comes over its
// control (`DewToolTipTiming`), on the side its call site names (`DewToolTipLayout`), and goes away when the pointer
// leaves, on a click, a key or a scroll, when its control moves from under the pointer with the window, when the app
// is no longer the active one (`DewToolTipCenter`), and by itself after a few seconds of the pointer resting there.
// It reads no app state: the app module tells the centre when tooltips stay hidden.

/// One tooltip row: a title, an SF Symbol before it, and its shortcut as key caps.
public struct DewToolTip: Identifiable, Equatable, Sendable {
  public var title: String
  /// SF Symbol shown before the title (20 pt slot).
  public var icon: String?
  /// Key-cap strings in display order (`["command", "arrow.left"]`, `["shift", "["]`, `["space"]` …).
  public var shortcut: [String]
  /// The title is markdown (a Settings tile's explanation). Titles are plain text otherwise: a page's title can hold
  /// `*` and `_`.
  public var markdown: Bool

  public init(_ title: String, icon: String? = nil, shortcut: [String] = [], markdown: Bool = false) {
    self.title = title
    self.icon = icon
    self.shortcut = shortcut
    self.markdown = markdown
  }

  public var id: String { title + "." + shortcut.joined(separator: ".") }

  /// Key caps are accent (primary) unless the combo contains shift or → (accentAlt).
  var keyCapStyle: DewKeyCap.Style {
    shortcut.contains("shift") || shortcut.contains("arrow.right") ? .secondary : .primary
  }
}

/// Where a tooltip's control is, for when it stays hidden (`DewToolTipCenter.gate`).
public enum DewToolTipLayer: Sendable, Equatable {
  /// The window's own controls: hidden while a modal covers them.
  case base
  /// A modal's own controls (Peek's buttons, a pop-up's bar).
  case modal
  /// A panel that shows while Dew isn't the active app (the permission guide over System Settings): never hidden by a
  /// modal or by the app going to the background.
  case standalone
}

public extension EnvironmentValues {
  /// Which layer the tooltips inside are on (`dewToolTipLayer`).
  @Entry var dewToolTipLayer = DewToolTipLayer.base
  /// No tooltip shows inside (`dewToolTipsHidden`: the sidebar slid out of the window under a still pointer; a closed
  /// folder's name, whose peek comes out where it would go).
  @Entry var dewToolTipsHidden = false
  /// The views inside are a row's (`dewToolTipLane`).
  @Entry var dewToolTipInLane = false
  /// The views are under a panel that can float over them in the same hosting view (`dewToolTipUnderPanel`).
  @Entry var dewToolTipUnderPanel = false
  /// The list row the views are in has the list's hover (`dewToolTipRowHovered`); nil: not in one.
  @Entry var dewToolTipRowHovered: Bool? = nil
}

public extension View {
  /// A tooltip with these rows, on `side` of the view (on the opposite side with no room there).
  /// - Parameters:
  ///   - externalHover: hover reported by an AppKit overlay covering the control (replaces SwiftUI hover tracking).
  ///   - showWhen: extra gate replacing the hover state for showing (the title pill shows its tooltip only while one
  ///     of its hover zones is hovered; its own hover still drives the delay).
  func dewToolTip(_ rows: [DewToolTip], side: DewToolTipSide = .below, kind: DewToolTipKind = .hint, externalHover: Bool? = nil,
                  showWhen: Bool? = nil) -> some View {
    modifier(DewToolTipModifier(rows: rows, side: side, kind: kind, lines: 8, externalHover: externalHover, showWhen: showWhen))
  }

  /// A one-row tooltip that is also the view's help for VoiceOver (what `.help` gave). None for an empty text.
  func dewToolTip(_ text: String, shortcut: [String] = [], side: DewToolTipSide = .below, kind: DewToolTipKind = .hint) -> some View {
    dewToolTip(text.isEmpty ? [] : [DewToolTip(text, shortcut: shortcut)], side: side, kind: kind)
      .accessibilityHint(Text(verbatim: text))
  }

  /// A tooltip with `text`, only while this view doesn't show the whole of it: it draws it cut off (a long page title
  /// in its row), or draws another text (`shown`: the name the person gave the page, where `text` is its title).
  /// - Parameters:
  ///   - shown: the text the view draws, when it isn't `text`.
  ///   - font: the font the view draws it in, when it isn't the environment's here (one set on the `Text` itself):
  ///     the text is measured in it.
  ///   - lines: most lines of `text` the tooltip shows (3: a title; more for a text the view shows several lines of).
  func dewToolTipReveal(_ text: String, shown: String? = nil, font: Font? = nil, lines: Int = 3, side: DewToolTipSide = .below)
    -> some View {
    modifier(DewToolTipRevealModifier(text: text, shown: shown ?? text, font: font, lines: lines, side: side))
  }

  /// Marks a row: the tooltips of the controls inside keep clear of the whole row on their side's axis (a page row's
  /// lock tooltip goes out past the row, not over its ✓).
  func dewToolTipLane() -> some View { modifier(DewToolTipLaneModifier()) }

  /// Marks a sidebar list row (page, folder, divider) with whether the list's own hover tracking has it under the pointer
  /// (`TabListController.reconcileHover`). SwiftUI's hover misses the exit in a list row (the pointer going down from the
  /// last page onto the Update card left the page's title tooltip up beside the card's, 2026-11-12): the tooltips
  /// inside show only while the row has the hover too, and go when it loses it.
  func dewToolTipRowHovered(_ hovered: Bool) -> some View { environment(\.dewToolTipRowHovered, hovered) }

  /// Marks controls a panel can float over in the same hosting view (the floating sidebar over the top bar and the
  /// page): no tooltip of theirs while the pointer is on the panel (`DewToolTipCenter.coveredByPanel`). A window's hit
  /// test can't tell them apart from the panel's own controls.
  func dewToolTipUnderPanel() -> some View { environment(\.dewToolTipUnderPanel, true) }

  /// Which layer the tooltips inside are on (default: the window's own controls).
  func dewToolTipLayer(_ layer: DewToolTipLayer) -> some View { environment(\.dewToolTipLayer, layer) }

  /// Hides the tooltips inside while `hidden` (and while a view around this one hides them).
  func dewToolTipsHidden(_ hidden: Bool) -> some View { transformEnvironment(\.dewToolTipsHidden) { $0 = $0 || hidden } }
}

/// One control's tooltip state: the pointer is over it, and its delay is over.
@MainActor
@Observable
final class DewToolTipSession {
  private(set) var hovering = false
  /// The delay is over: the tooltip may show.
  private(set) var ready = false
  /// It showed at once after another one (`DewToolTipTiming`): no fade.
  private(set) var instant = false
  /// Counts `retry` calls: a change redraws the view, which shows the tooltip if it may show now.
  private(set) var retries = 0
  /// It was up for its whole time with the pointer still resting on the control (`DewToolTipTiming.lifetime`): it
  /// fades out, and stays away until the pointer leaves the control and comes back.
  private(set) var expired = false
  /// Its bubble is up (`DewToolTipAnchor.Coordinator`).
  @ObservationIgnored var presented = false { didSet { if presented != oldValue { presentedChanged() } } }
  @ObservationIgnored private var lifeTask: Task<Void, Never>?
  @ObservationIgnored var kind = DewToolTipKind.hint
  @ObservationIgnored var layer = DewToolTipLayer.base
  /// Its control is inside a row (`dewToolTipLane`).
  @ObservationIgnored var inLane = false
  /// A panel can float over its control (`dewToolTipUnderPanel`).
  @ObservationIgnored var underPanel = false
  /// Takes its bubble off the screen now (`DewToolTipAnchor.Coordinator`).
  @ObservationIgnored var closeNow: (() -> Void)?
  /// This window moved or changed size: whether that took the control from under the pointer
  /// (`DewToolTipAnchor.Coordinator`).
  @ObservationIgnored var leftPointer: ((ObjectIdentifier) -> Bool)?
  /// The pointer is over the control (`DewToolTipAnchor.Coordinator`): which of two bubbles stays (`mayPresent`).
  @ObservationIgnored var pointerIsOver: (() -> Bool)?
  /// It takes no part in tooltips showing at once after one another: a cut-off text, a control inside a row.
  var alwaysWaits: Bool { kind == .reveal || inLane }
  @ObservationIgnored private var task: Task<Void, Never>?
  /// When the waiting tooltip shows (uptime).
  @ObservationIgnored private var showsAt: TimeInterval = 0

  private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

  func hover(_ inside: Bool) {
    let center = DewToolTipCenter.shared
    if !inside, presented, !alwaysWaits { center.timing.hid(at: now) }
    reset()
    if hovering != inside { hovering = inside }
    guard inside else {
      center.remove(self)
      return
    }
    center.add(self)
    let delay = self.delay
    guard delay > 0 else {
      instant = true
      ready = true
      return
    }
    showsAt = now + delay
    task = Task { @MainActor [weak self] in
      // A scroll meanwhile moves `showsAt` on (`wait`).
      while let self, self.now < self.showsAt {
        do { try await Task.sleep(for: .seconds(self.showsAt - self.now)) } catch { return }
      }
      guard let self, !Task.isCancelled else { return }
      self.task = nil
      self.ready = true
    }
  }

  /// A click, a key, a scroll or a modal took it away: gone at once, with no fade (the person is acting; and a bubble
  /// still fading as the click closes its window kept that window alive), until the pointer leaves the control and
  /// comes back.
  func dismiss() {
    reset()
    closeNow?()
    DewToolTipCenter.shared.remove(self)
  }

  /// Its delay is over but it wasn't allowed to show (`DewToolTipCenter.gate`), and now may be: shows it.
  func retry() {
    if ready, !presented { retries += 1 }
  }

  /// A scroll while it waits: it waits its whole delay again (what's under the pointer is moving).
  func wait() {
    guard task != nil else { return }
    showsAt = now + delay
  }

  private func presentedChanged() {
    lifeTask?.cancel()
    lifeTask = nil
    guard presented else { return }
    let lifetime = DewToolTipTiming.lifetime(for: kind)
    lifeTask = Task { @MainActor [weak self] in
      do { try await Task.sleep(for: .seconds(lifetime)) } catch { return }
      guard let self, self.presented else { return }
      self.lifeTask = nil
      // It fades out, also one that showed at once after another (no fade then).
      if self.instant { self.instant = false }
      self.expired = true
    }
  }

  /// The control is gone.
  func end() {
    task?.cancel()
    task = nil
    lifeTask?.cancel()
    lifeTask = nil
    DewToolTipCenter.shared.remove(self)
  }

  private var delay: TimeInterval {
    let center = DewToolTipCenter.shared
    return center.timing.delay(for: kind, reduceHints: center.reduceHints, now: now, inRow: alwaysWaits,
                               anotherShown: center.anotherShown(than: self))
  }

  private func reset() {
    task?.cancel()
    task = nil
    if ready { ready = false }
    if instant { instant = false }
    if expired { expired = false }
  }
}

private struct DewToolTipModifier: ViewModifier {
  let rows: [DewToolTip]
  let side: DewToolTipSide
  let kind: DewToolTipKind
  /// Most lines a wrapped title shows.
  let lines: Int
  let externalHover: Bool?
  let showWhen: Bool?
  /// The view that owns the bubble's window exists only while the pointer is over the control (a cut-off text's: one
  /// on every row of the page list would be there for nothing). A row's controls get that without asking
  /// (`anchorsWithPointer`).
  var anchorsOnHover = false

  @Environment(Palette.self) private var palette: Palette?
  @Environment(\.animationPolicy) private var animationPolicy
  @Environment(\.dewToolTipLayer) private var layer
  @Environment(\.dewToolTipsHidden) private var hidden
  @Environment(\.dewToolTipInLane) private var inLane
  @Environment(\.dewToolTipUnderPanel) private var underPanel
  @Environment(\.dewToolTipRowHovered) private var rowHovered
  @State private var session = DewToolTipSession()
  /// The row's hover went while SwiftUI still had the pointer on the control (`rowHovered`).
  @State private var droppedByRow = false

  func body(content: Content) -> some View {
    let shows = shouldShow
    content
      // Pointer action: none — shows a control's tooltip
      .onHover { inside in
        guard externalHover == nil else { return }
        droppedByRow = false
        hoverChanged(inside)
      }
      .onChange(of: externalHover) { _, inside in
        if let inside { hoverChanged(inside) }
      }
      // Its zone came under the pointer (the title pill's title): the wait starts there, not where the pointer first came
      // onto the control (the tooltip showed at once on reaching the zone).
      .onChange(of: showWhen) { old, new in
        if new == true, old != true, session.hovering, !session.presented { hoverChanged(true) }
      }
      .overlay {
        if !anchorsWithPointer || session.hovering {
          DewToolTipAnchor(isPresented: shows, rows: rows, palette: palette, animates: animationPolicy.enabled && !session.instant,
                           side: side, lines: lines, layer: layer, session: session, retries: session.retries)
            .allowsHitTesting(false)
        }
      }
      // Hidden under a still pointer (the sidebar slid out): no exit comes, and it would be back as the sidebar is.
      .onChange(of: hidden) { _, hidden in if hidden { DewToolTipCenter.shared.dismiss(session) } }
      // The row lost the hover where SwiftUI's own exit may never come: the control isn't hovered any more. (Not the
      // other way: SwiftUI's enter starts the wait, whichever of the two hears the pointer first.) Back on the row with
      // SwiftUI still holding the pointer on the control, no enter comes either: hovered again (SwiftUI's next hover
      // check, on the pointer's first move in the row, sends the exit if it's elsewhere in the row).
      .onChange(of: rowHovered) { _, rowHovered in
        if rowHovered == false, session.hovering {
          hoverChanged(false)
          droppedByRow = true
        } else if rowHovered == true, droppedByRow {
          droppedByRow = false
          hoverChanged(true)
        }
      }
      .onDisappear { session.end() }
  }

  /// Its anchor is made only while the pointer is over the control: a cut-off text's (`anchorsOnHover`), and every one
  /// inside a row (`dewToolTipLane`, e.g. the page list's pages, folders and dividers, the workspace title, Lazy
  /// Search's history, the workspace actions, the Update and player cards), where the same few controls repeat on every
  /// row: most of the app's always-there anchors (about 120). A row's tooltip always waits its delay
  /// (`DewToolTipTiming.delay`, `inRow`), so its anchor is in its window before the bubble may show, and never shows at
  /// once after another one, so it fades on the pointer's exit as before (`DewToolTipAnchor.dismantleNSView` fades with
  /// its last update's `animates`). Controls outside rows keep theirs: a hint there can show at once, in the same
  /// update that would make its anchor.
  private var anchorsWithPointer: Bool {
    anchorsOnHover || (inLane && !DewToolTipAnchors.always)
  }

  private var shouldShow: Bool {
    (showWhen ?? session.hovering) && session.ready && !session.expired && !rows.isEmpty && !hidden && rowHovered != false
  }

  private func hoverChanged(_ inside: Bool) {
    session.kind = kind
    session.layer = layer
    session.inLane = inLane
    session.underPanel = underPanel
    // Hidden: nothing to wait for (and no key monitor kept for it).
    session.hover(inside && !hidden)
  }
}

enum DewToolTipAnchors {
  /// Kill switch, `DEW_TOOLTIP_ANCHORS_ALWAYS=1`: a row's tooltips keep an anchor whether or not the pointer is there,
  /// as before (a cut-off text's is still made on hover only).
  static let always = ProcessInfo.processInfo.environment["DEW_TOOLTIP_ANCHORS_ALWAYS"] == "1"
}

/// `dewToolTipLane`: marks the row's frame while the pointer is over the row (a marker on every row of the page list
/// would be there for nothing), and tells the tooltips inside that they are a row's.
private struct DewToolTipLaneModifier: ViewModifier {
  @State private var hovering = false

  func body(content: Content) -> some View {
    content
      .environment(\.dewToolTipInLane, true)
      .background {
        if hovering { DewToolTipLaneMarker().allowsHitTesting(false) }
      }
      // Pointer action: none — the hover look
      .onHover { hovering = $0 }
  }
}

/// `dewToolTipReveal`: measures the drawn text unlimited at the view's width while the pointer is over it; taller than
/// the view means the view shows it cut off.
private struct DewToolTipRevealModifier: ViewModifier {
  let text: String
  let shown: String
  let font: Font?
  let lines: Int
  let side: DewToolTipSide
  @Environment(\.font) private var environmentFont
  @Environment(\.dewToolTipRowHovered) private var rowHovered
  @State private var hovering = false
  @State private var truncated = false
  /// As `DewToolTipModifier.droppedByRow`.
  @State private var droppedByRow = false

  func body(content: Content) -> some View {
    content
      .background {
        if hovering {
          GeometryReader { g in
            let height = g.size.height
            Text(verbatim: shown)
              .font(font ?? environmentFont)
              .lineLimit(nil)
              .frame(width: g.size.width, alignment: .leading)
              .fixedSize(horizontal: false, vertical: true)
              .onGeometryChange(for: Bool.self) { $0.size.height > height + 1 } action: { truncated = $0 }
              .hidden()
          }
          .allowsHitTesting(false)
          .accessibilityHidden(true)
        }
      }
      // Pointer action: none — shows a control's tooltip
      .onHover { inside in
        droppedByRow = false
        hovering = inside
        if !inside { truncated = false }
      }
      .onChange(of: rowHovered) { _, rowHovered in
        if rowHovered == false, hovering {
          hovering = false
          truncated = false
          droppedByRow = true
        } else if rowHovered == true, droppedByRow {
          droppedByRow = false
          hovering = true
        }
      }
      .modifier(DewToolTipModifier(rows: (truncated || shown != text) && !text.isEmpty ? [DewToolTip(text)] : [], side: side,
                                   kind: .reveal, lines: lines, externalHover: nil, showWhen: nil, anchorsOnHover: true))
  }
}
