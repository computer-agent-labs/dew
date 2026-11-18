import AppKit
import DewCore
import SwiftUI

// "Your buttons"' views in the top bar (TopBarButtons.swift): kept apart so the AppKit twin shares
// what a place's buttons show and do.

/// A button of the layout drawn in the top bar's style away from its own place: a built-in moved here (it runs its
/// command), one of the person's own commands, or a space.
struct TopBarItemButton: View {
  @Environment(\.toolbarInk) private var ink
  @Environment(AppState.self) private var app
  let item: ButtonLayout.Item

  var body: some View {
    switch item {
    case .builtIn(let b):
      Button { BarButtons.run(item, app: app) } label: {
        if b == .focusMode {
          // Drawn by Core Animation, as at home: its symbol and ink change inside the shell's slide (`LayerSymbol`).
          LayerSymbol(name: app.focus.focusMode ? "target" : "circle.circle", color: ink?.icon ?? Color.secondary,
                      font: .system(size: Metrics.topBarSymbolSize))
        } else {
          IconGlyph(icon: BarButtons.liveIcon(b, app: app), font: .system(size: Metrics.topBarSymbolSize), size: nil)
        }
      }
      .buttonStyle(TopBarButtonStyle())
      .dewToolTip([BarButtons.toolTip(b, app: app)])
      .accessibilityLabel(b.title)
      .accessibilityIdentifier("topbar.\(b.rawValue)")
      .e2eFrame("topbar.\(b.rawValue)")
      // Moved out of its own place (or, for Lazy Search, into the top bar): its guide anchor comes with it.
      .uiAnchors(b.anchorID.map { [$0] } ?? [])
    case .command(let id):
      let env = app.commandSystem?.env
      let row = env?.row(id)
      let icon = BarButtons.icon(id, row: row)
      Button { env?.run(id) } label: {
        IconGlyph(icon: icon, font: .system(size: Metrics.topBarSymbolSize), size: icon.isIconLike ? nil : 16, imageCornerRadius: 3)
      }
      .buttonStyle(TopBarButtonStyle(options: row?.disabled ?? true ? [.useSystemIcon, .disabled] : [.useSystemIcon]))
      .disabled(row?.disabled ?? true)
      .dewToolTip([DewToolTip(BarButtons.title(item, app: app), shortcut: row.flatMap { env?.rowShortcutStrings(id, row: $0) } ?? [])])
      .accessibilityLabel(BarButtons.title(item, app: app))
      .accessibilityIdentifier("topbar.own.\(id.rawValue)")
      .e2eFrame("topbar.own.\(id.rawValue)")
    case .space:
      ButtonSpaceSlot(width: ButtonSpaceSlot.barWidth)
    case .unknown:
      EmptyView()
    }
  }
}

// MARK: - A popover in the window's light or dark

/// A popover from the top bar (the "…" lists, the site's settings) in the window's own light or dark, not the page band's
/// (`toolbarInk`).
private struct InWindowAppearance: ViewModifier {
  @Environment(Palette.self) private var palette

  func body(content: Content) -> some View {
    content
      .environment(\.colorScheme, palette.resolvedColorScheme)
      .environment(\.toolbarInk, nil)
      .background(PopoverWindowAppearance(dark: palette.resolvedColorScheme == .dark))
  }
}

/// Sets the appearance of the popover window it's in, as it arrives and whenever it changes: light or dark, high
/// contrast while Increase Contrast is on. Any other window is left alone.
private struct PopoverWindowAppearance: NSViewRepresentable {
  let dark: Bool

  final class Probe: NSView {
    var dark = false { didSet { apply() } }
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      apply()
    }
    func apply() {
      guard let window, String(describing: type(of: window)).contains("Popover") else { return }
      let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
      let name: NSAppearance.Name = contrast ? (dark ? .accessibilityHighContrastDarkAqua : .accessibilityHighContrastAqua)
        : (dark ? .darkAqua : .aqua)
      if window.appearance?.name != name { window.appearance = NSAppearance(named: name) }
    }
  }

  func makeNSView(context: Context) -> Probe {
    let probe = Probe()
    probe.dark = dark
    return probe
  }

  func updateNSView(_ probe: Probe, context: Context) { probe.dark = dark }
}

extension View {
  func inWindowAppearance() -> some View { modifier(InWindowAppearance()) }
}
