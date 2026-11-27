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

  /// A bubble with its tip at the bottom (the create menu's, above its "+"), its content's cut laid out while no window
  /// holds its layers (as it opens, before the window takes them in): what the cut covers just inside the body's top
  /// and just above the bottom edge beside the tip, in the bubble's top-down points.
  static func shortChainCut() -> PopoverShortChainCut? {
    let body = CGSize(width: 300, height: 200)
    let layout = DewPopoverLayout.place(body: body, anchor: CGRect(x: 400, y: 100, width: 20, height: 20),
                                        screen: CGRect(x: 0, y: 0, width: 1000, height: 800), preferred: .top,
                                        cornerRadius: DewPopover.cornerRadius)
    let shape = PopoverBubbleShape(side: layout.side, tip: layout.tip, cornerRadius: DewPopover.cornerRadius,
                                   style: DewPopoverLayout.tipStyle)
    let view = DewPopoverFrameView(frame: CGRect(origin: .zero, size: layout.frame.size))
    view.setContent(NSView())
    view.apply(layout, shape: shape, body: body, dark: false)
    view.layoutSubtreeIfNeeded()
    let size = layout.frame.size, t = DewPopoverLayout.tipStyle.length
    // No cut laid out at all fails as the wrong way up would (nil is today's app's: SwiftUI cuts it itself).
    guard let cut = view.contentCut else {
      return PopoverShortChainCut(tipAtBottom: layout.side == .bottom, bodyTop: false, besideTipAtBottom: true)
    }
    return PopoverShortChainCut(tipAtBottom: layout.side == .bottom,
                                bodyTop: cut.contains(CGPoint(x: size.width / 4, y: 3)),
                                besideTipAtBottom: cut.contains(CGPoint(x: size.width / 4, y: size.height - t / 2)))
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
