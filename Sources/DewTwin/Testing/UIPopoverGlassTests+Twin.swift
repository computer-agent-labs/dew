#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

// The AppKit twin's side of UIPopoverGlassTests (UIPopoverGlassTests+SwiftUI.swift is today's): the agents panel's
// popover as the twin's `AgentStatusItem` makes it, and the stand-in spot's three popovers with the twin's own contents,
// each in Dew's own popover (`DewPopover`) as its site shows it.

extension PopoverGlassProbe {
  static var agentsPopover: (@MainActor () -> DewPopover)? = {
    let popover = DewPopover()
    popover.behavior = .transient
    let controller = NSViewController()
    let panel = TwinAgentsPanel()
    controller.view = DewPopoverFallbackFill(panel, app: nil)
    controller.preferredContentSize = panel.fittingSize
    popover.contentViewController = controller
    popover.contentSize = panel.fittingSize
    return popover
  }

  /// The stand-in spot over the page: shows `state.kind`'s popover with its own content and the call its site makes.
  static func standInSpot(state: PopoverGlassStandIn, host: String, commands: CommandSystem, app: AppState) -> NSView {
    PopoverGlassStandInSpot(state: state, host: host, commands: commands, app: app)
  }

  /// Every popover's colour by its new rule (`DewPopoverFill`) against its site's old code, copied as it was, on
  /// macOS 26 and before it (no Mac on the route runs macOS 15), light and dark, for the themes a palette can take:
  /// the rows that differ, by site, theme, look and macOS. Empty: every site keeps its colour.
  static func fillRuleMismatches() -> [String]? {
    typealias C = DewPopoverFill.Colors
    func glass(_ c: C, _ dark: Bool) -> NSColor { c.background.opacity(dark ? c.dark : c.light) }
    // The old code of each site, as it painted before the popover took its colour over.
    let opaqueBefore26: (C, Bool, Bool) -> NSColor? = { c, dark, m26 in m26 ? glass(c, dark) : c.background.opacity(1) }
    let noneBefore26: (C, Bool, Bool) -> NSColor? = { c, dark, m26 in m26 ? glass(c, dark) : nil }
    let everyMacOS: (C, Bool, Bool) -> NSColor? = { c, dark, _ in glass(c, dark) }
    let solid: (C, Bool, Bool) -> NSColor? = { c, _, _ in c.background.withAlphaComponent(1) }
    let sites: [(String, (C, Bool, Bool) -> NSColor?, DewPopoverFill.Rule)] = [
      ("create menu", opaqueBefore26, .frostFrom26(opaqueBefore26: true)),
      ("Workspace Settings", opaqueBefore26, .frostFrom26(opaqueBefore26: true)),
      ("translator", opaqueBefore26, .frostFrom26(opaqueBefore26: true)),
      ("mini-window list", opaqueBefore26, .frostFrom26(opaqueBefore26: true)),
      ("extension title row, list", noneBefore26, .frostFrom26(opaqueBefore26: false)),
      ("extension title row, new extension", noneBefore26, .frostFrom26(opaqueBefore26: false)),
      ("Dew Agent Explain", noneBefore26, .frostFrom26(opaqueBefore26: false)),
      ("shortcut recorder", noneBefore26, .frostFrom26(opaqueBefore26: false)),
      ("overflow list", everyMacOS, .frost),
      ("fallback frost (8 sites)", everyMacOS, .frost),
      ("agents panel (no theme)", everyMacOS, .frost),
      ("menu list", solid, .solid),
    ]
    let palettes: [(String, Palette)] = [
      ("Light", Palette(setting: .light)), ("Dark", Palette(setting: .dark)),
      ("System light", Palette(setting: .system)), ("System dark", Palette(setting: .system, systemIsDark: true)),
      ("Magic", Palette(setting: .magic)), ("Magic dark", Palette(setting: .magic, systemIsDark: true)),
      ("Personal", Palette(setting: .custom)), ("Incognito", Palette(setting: .magic, incognito: true)),
    ]
    var mismatches: [String] = []
    for (site, old, rule) in sites {
      let inputs: [(String, C)] = site == "agents panel (no theme)" ? [("no theme", C.plain)]
        : palettes.map { ($0.0, site.hasPrefix("extension") || site == "translator" ? C(TwinPaletteColors($0.1)) : C($0.1)) }
      for (theme, colors) in inputs {
        for dark in [false, true] {
          let appearance = NSAppearance(named: dark ? .darkAqua : .aqua) ?? NSAppearance.currentDrawing()
          for m26 in [true, false] {
            let was = old(colors, dark, m26)?.cgColor(in: appearance)
            let now = DewPopoverFill.color(rule, colors, dark: dark, macOS26: m26)?.cgColor(in: appearance)
            let same: Bool = switch (was, now) {
            case (nil, nil): true
            case let (a?, b?): a.components?.count == b.components?.count
              && zip(a.components ?? [], b.components ?? []).allSatisfy { abs($0 - $1) < 1e-6 }
            default: false
            }
            if !same {
              mismatches.append("\(site), \(theme), \(dark ? "dark" : "light"), macOS \(m26 ? "26+" : "15"): was \(was.map { "\($0)" } ?? "none"), now \(now.map { "\($0)" } ?? "none")")
            }
          }
        }
      }
    }
    return mismatches
  }

  /// The popover's bubble as placed, for the check beside its tip (`DewPopoverFrameView.tipCheck`); nil when the window
  /// isn't one of our popovers or has no bubble.
  static func tipCheck(_ popover: NSWindow) -> PopoverTipCheck? {
    guard let g = (popover.contentView as? DewPopoverFrameView)?.tipCheck() else { return nil }
    let side = switch g.side { case .top: "top"; case .bottom: "bottom"; case .leading: "leading"; case .trailing: "trailing" }
    return PopoverTipCheck(side: side, size: g.size, inTip: g.inTip, middle: g.middle, strips: g.strips)
  }
}

/// A spot that shows one of three popovers (`PopoverGlassStandInView`'s, in AppKit): the shelves' icon picker below it,
/// the password generator beside it, a site's settings below it. A popover closed from outside clears `state.kind`, as
/// today's binding does.
@MainActor
final class PopoverGlassStandInSpot: NSView, NSPopoverDelegate {
  private let state: PopoverGlassStandIn
  private let host: String
  private let commands: CommandSystem
  private let app: AppState
  private var popover: DewPopover?
  private var shownKind: PopoverGlassStandIn.Kind?
  private var observation: TwinObservation?

  init(state: PopoverGlassStandIn, host: String, commands: CommandSystem, app: AppState) {
    self.state = state
    self.host = host
    self.commands = commands
    self.app = app
    super.init(frame: .zero)
    observation = TwinObservation(value: { [weak state] in state?.kind }, changed: { [weak self] _ in self?.sync() })
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil { close() } else { sync() }
  }

  private func sync() {
    let kind = state.kind
    guard kind != shownKind || (kind != nil && popover == nil) else { return }
    close()
    guard let kind, window != nil, let content = makeContent(kind) else { return }
    shownKind = kind
    let controller = NSViewController()
    controller.view = content
    let popover = DewPopover()
    popover.contentViewController = controller
    popover.contentSize = content.frame.size
    popover.behavior = .transient
    popover.animates = app.preferences.enableAnimations
    popover.delegate = self
    popover.appearance = NSAppearance(named: app.palette.resolvedColorScheme == .dark ? .darkAqua : .aqua)
    self.popover = popover
    // `arrowEdge: .bottom` for the icon picker and the site's settings, `.trailing` for the generator (a flipped spot's
    // bottom is its max Y).
    popover.show(relativeTo: bounds, of: self, preferredEdge: kind == .passwordGenerator ? .maxX : .maxY)
  }

  private func makeContent(_ kind: PopoverGlassStandIn.Kind) -> NSView? {
    let made: NSView
    switch kind {
    case .shelfIcon:
      // `FolderIconPicker(selected: nil) { _ in }`, as the shelves show it.
      let picker = TwinIconPicker(app: app, sections: false, hasDefault: true, width: 270, selected: { nil }, onPick: { _ in })
      picker.frame = CGRect(x: 0, y: 0, width: 270, height: picker.popoverHeight)
      made = picker
    case .passwordGenerator:
      let generator = TwinPasswordGenerator(app: app, accent: app.palette.accent) { [weak self] _ in self?.state.kind = nil }
      generator.frame = CGRect(origin: .zero, size: generator.fittingSize)
      made = generator
    case .siteSettings:
      guard let editor = commands.sitePreferenceEditor(host: host, privateProfile: nil) else { return nil }
      let view = TwinSitePreferencesView(editor: editor, env: commands.env, app: app, showsWebsiteData: true)
      view.frame = CGRect(origin: .zero, size: CGSize(width: 350, height: view.height(width: 350)))
      made = view
    }
    // Each with the frame's frost behind it, as its site's popover gives it (`popoverFill` / the fallback fill).
    let filled = DewPopoverFallbackFill(made, app: app)
    filled.frame = made.frame
    return filled
  }

  private func close() {
    shownKind = nil
    guard let popover else { return }
    self.popover = nil
    popover.delegate = nil
    popover.closeNow()
  }

  func popoverDidClose(_ notification: Notification) {
    guard let closing = notification.object as? DewPopover, closing === popover else { return }
    popover = nil
    let kind = shownKind
    shownKind = nil
    // Closed by a click outside or Esc: the binding hears it.
    if let kind, state.kind == kind { state.kind = nil }
  }
}
