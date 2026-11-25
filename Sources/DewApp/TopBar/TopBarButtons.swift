import AppKit
import DewCore
import SwiftUI

/// "Your buttons" (`ButtonLayout`): what a place's buttons show now and what they do. A built-in in its own place is
/// drawn by the view made for it there (the top bar's `TopBarRightButtons.home`, the title pill's own), so it never
/// drifts from what the bar always did; anywhere else, and from a "…" list, it runs its command (`BuiltIn.command`).
@MainActor
enum BarButtons {
  /// Whether a built-in's rule lets it show now, in either bar: downloads while there are some, Dew Agent unless Ask Dew is
  /// off in Settings › AI (it shows while its chat is open or a reword runs, to say so; `A` still says it's off).
  static func applies(_ b: ButtonLayout.BuiltIn, app: AppState) -> Bool {
    switch b {
    case .downloads: return app.downloads.hasDownloads
    case .dewAgent:
      return (app.rightPanel.showing && app.rightPanel.sideViewType == .assistant) || app.mainPaneTab?.liveState.isDewAgentRewording == true
        || app.backend?.ai.isOn(.chat) != false
    default: return true
    }
  }

  /// Whether a command runs here now (the command bar offers its row): one of the person's own that's off, for another
  /// workspace, or an AI one with Ask Dew off doesn't. A hidden one doesn't count toward `ButtonLayout.maxOwnButtons`.
  static func runs(_ id: CommandID, app: AppState) -> Bool { app.commandSystem?.env.row(id) != nil }

  /// A command's glyph as a button: its row's, but New page's magnifier (its command-bar row's) would read as a second
  /// Lazy Search on a bar, so it's a plus there.
  static func icon(_ id: CommandID, row: CommandRow?) -> IconSpec {
    if id == .newPage { return .symbol("plus") }
    return row?.icon ?? .symbol("command")
  }

  /// The layout's `Counting`, as the editor checks a place's room.
  static func counting(_ app: AppState) -> ButtonLayout.Counting { { runs($0, app: app) } }

  /// A place's buttons that show now (by their rule), spaces only between two of them. Back and forward and reload are
  /// the title pill's to place (`TitleBarPill`); they're left out here.
  static func shown(_ place: ButtonLayout.Place, app: AppState) -> [ButtonLayout.Item] {
    ButtonLayout.spacedOut(app.preferences.buttonLayout.items(place).filter { item in
      switch item {
      case .builtIn(.backForward), .builtIn(.reload): return place != .titleBar && item == .builtIn(.reload)
      // Drawn by the sidebar's row itself, first (`TopBarLeftSegment`).
      case .builtIn(.sidebarToggle): return false
      case .builtIn(let b): return applies(b, app: app)
      case .command(let id): return runs(id, app: app)
      case .space: return true
      case .unknown: return false
      }
    })
  }

  /// Runs a button away from its own place, or from a "…" list: its command, as the command bar runs it.
  static func run(_ item: ButtonLayout.Item, app: AppState) {
    guard let command = item.command else { return }
    app.commandSystem?.env.run(command)
  }

  /// A button's name in lists, tooltips and VoiceOver: a built-in's, a command's row's, or, for one of the person's own
  /// that can't run here, its name in the library (never its id).
  static func title(_ item: ButtonLayout.Item, app: AppState) -> String {
    ButtonOverflowList.describe(item, env: app.commandSystem?.env, library: app.library).title
  }

  /// The glyph a built-in shows away from its own place, as it is now: focus mode's target while on, Dew Agent filled while
  /// its chat shows or a reword runs, reload's stop while loading.
  static func liveIcon(_ b: ButtonLayout.BuiltIn, app: AppState) -> IconSpec {
    switch b {
    case .focusMode: return .symbol(app.focus.focusMode ? "target" : "circle.circle")
    case .dewAgent:
      let active = (app.rightPanel.showing && app.rightPanel.sideViewType == .assistant) || app.mainPaneTab?.liveState.isDewAgentRewording == true
      return .custom(active ? "dew.sparkle.filled" : "dew.sparkle")
    case .reload: return .symbol((app.mainPaneTab ?? app.focusedTab)?.liveState.displaysLoading == true ? "xmark" : "arrow.clockwise")
    default: return b.icon
    }
  }

  /// A built-in's tooltip away from its own place, as its own says it.
  static func toolTip(_ b: ButtonLayout.BuiltIn, app: AppState) -> DewToolTip {
    switch b {
    case .focusMode:
      return DewToolTip("\(app.focus.focusMode ? "Leave" : "Enter") focus mode",
                        shortcut: app.focus.focusMode ? app.keycaps(Shortcut(.escape, .command)) : app.keycaps(.focusMode))
    case .splitScreen: return DewToolTip("\(app.rightPanel.showing ? "Close" : "Open") side page", shortcut: app.keycaps(.toggleRightPanel))
    case .downloads:
      let showing = app.rightPanel.showing && app.rightPanel.sideViewType == .downloadManager
      return DewToolTip(showing ? "Hide downloads" : "Show downloads")
    case .reload:
      let loading = (app.mainPaneTab ?? app.focusedTab)?.liveState.displaysLoading == true
      return DewToolTip(loading ? "Stop loading" : "Reload page", shortcut: app.keycaps(.reloadPage))
    default: return DewToolTip(b.title, shortcut: app.keycaps(b.command))
    }
  }

  /// A new group at downloads, and at the side page's button unless downloads is just before it (the cluster's two
  /// groups as they always were).
  static func groups(_ items: [ButtonLayout.Item]) -> [[ButtonLayout.Item]] {
    var groups: [[ButtonLayout.Item]] = []
    for item in items {
      let starts = item == .builtIn(.downloads) || (item == .builtIn(.splitScreen) && groups.last?.last != .builtIn(.downloads))
      if starts || groups.isEmpty, groups.last?.isEmpty != true { groups.append([]) }
      groups[groups.count - 1].append(item)
    }
    return groups
  }
}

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

/// The variants a place may be drawn as, most buttons first (the place shows the first that fits: `TopBarRightButtons`
/// and the title pill pick it from their room, the sidebar's row by `ViewThatFits`): its first `keep` buttons and, when
/// some folded, a "…" listing the rest. The last keeps none.
struct ButtonFold: Identifiable {
  let shown: [ButtonLayout.Item]
  let folded: [ButtonLayout.Item]
  /// How many folded: the variant with none folded is the same view whatever comes or goes (a download starting, a
  /// button added), so the place's buttons aren't torn down and rebuilt, and they glide (keyed by how many showed, a
  /// download starting would rebuild the whole cluster).
  var id: Int { folded.count }

  static func variants(_ items: [ButtonLayout.Item]) -> [ButtonFold] {
    var out: [ButtonFold] = []
    var seen = Set<Int>()
    for keep in stride(from: items.count, through: 0, by: -1) {
      let (shown, folded) = ButtonLayout.fold(items, keep: keep)
      // A space folding with its neighbour gives the same variant twice.
      guard seen.insert(folded.count).inserted else { continue }
      out.append(ButtonFold(shown: shown, folded: folded))
    }
    return out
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
