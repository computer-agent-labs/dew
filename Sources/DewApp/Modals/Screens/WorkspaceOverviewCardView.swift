import AppKit
import DewCore
import SwiftUI

/// A workspace's card in the Workspaces sheet (`WorkspaceOverviewModalView`), in the Archived Workspaces cards' family:
/// its name and icon (as the sidebar's workspace title) over its pages, as the sidebar lists them (folders and dividers, subpages, Side). A
/// click opens the workspace as it was left. A row matching the search opens its page. The card rises under the
/// pointer and takes a dragged page.
struct WorkspaceOverviewCardView: View {
  let state: WorkspaceOverviewState
  let card: WorkspaceOverview.Card
  /// The workspaces its pages' menus offer (its own kind's; its own is left out there).
  let moveTargets: [Workspace]
  /// Its pages are drawn; a card the strip doesn't show yet keeps only its frame (`WorkspaceOverviewCardSlot`).
  var drawsRows = true
  var searching = false
  /// Its pages glide in from the top down as they're first drawn (`WorkspaceOverviewState.glidesRows`).
  var glides = false
  /// The glide has played (rows hidden before it, when `glides`).
  @State private var glided = false
  @Environment(Palette.self) private var palette: Palette?
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.animationPolicy) private var animationPolicy
  private var theme: CommandTheme { CommandTheme(palette) }
  /// The list's scroll view's height, which its room under the rows fills.
  @State private var listHeight: CGFloat = 0
  private var workspace: Workspace { card.workspace }

  /// The list's fades: about two thirds of a row at the top, a row at the bottom (the sidebar's 12 and 16 pt, at the
  /// cards' size).
  static let fadeTop: CGFloat = 20
  static let fadeBottom: CGFloat = 32

  /// How many times a card's body has been evaluated (the speed test counts them while the strip moves).
  static var bodies = 0

  /// The rows kept built: more than the tallest sheet's card shows (760 pt less its name and header, rows 34 pt apart).
  static let keptRows = 20

  var body: some View {
    let _ = Self.bodies += 1
    let radius = ShellGeometry.cardCornerRadius(windowCornerRadius: state.app.layout.windowCornerRadius)
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    let verdict = state.verdict(for: workspace)
    let isTarget = state.dropTarget == workspace.id
    // A page is being dragged that this card can't take (and isn't from here): it steps back.
    let refuses = verdict != nil && verdict != .allowed && verdict != .sameWorkspace
    // One card is raised: the last one under the pointer (hovered, it looks embossed), else the
    // keys' card, so they show where they are even on this workspace's card, else the window's own. The last one
    // pointed at or keyed to wins (`WorkspaceOverviewState.hover`).
    let raised = state.drawFlag(workspace.id).raised
    // The whole card is a button (its name and its rows are buttons of their own, which take their clicks first): a
    // button takes the click that also brings the window forward, which a bare tap gesture doesn't get.
    Button { state.open(workspace) } label: {
      VStack(alignment: .leading, spacing: 0) {
        header
        list
      }
      .frame(width: WorkspaceOverviewLayout.cardWidth)
      .frame(maxHeight: .infinity, alignment: .top)
      .contentShape(shape)
    }
    .buttonStyle(WorkspaceOverviewCardButtonStyle())
    .onChange(of: drawsRows, initial: true) { _, draws in if draws { state.rowsShown.insert(workspace.id) } }
    // The window's own workspace is the raised card, as the page a workspace shows is the raised row in the sidebar
    // (no ring; "embossed or raised similar to page rows"): its fill whole and the rows' emboss
    // around it, the other cards a step back.
    //
    // The raise and the verdict ease over 0.15 s on these layers only (`raiseAnimation`): the fill, the outlines, the
    // emboss, the lift and the dimming. Not on the card as a whole, which took everything else that changed in the same
    // update with it (timing the whole card was a bug): a search's card sliding to its new
    // place, a row's highlight fading in as the pointer crossed to the next card.
    .background {
      ZStack {
        shape.fill(theme.background.opacity(raised ? 1 : (colorScheme == .dark ? 0.55 : 0.6)))
        // In the dark a whole fill is hardly lighter than a faint one: the raised card is a shade up.
        if raised && colorScheme == .dark { shape.fill(Color.white.opacity(0.055)) }
      }
      .animationWrapper(Self.raiseAnimation, value: raised)
    }
    .overlay {
      ZStack {
        if verdict == .allowed {
          // Where a dragged page can go (bold, as every drop area in Dew).
          PageDropOutline(color: theme.accent, isLit: isTarget, cornerRadius: radius)
        } else if !raised {
          shape.strokeBorder(Color.secondary.opacity(0.14), lineWidth: 0.5)
        }
      }
      .allowsHitTesting(false)
      .animationWrapper(Self.raiseAnimation, value: verdict)
      .animationWrapper(Self.raiseAnimation, value: raised)
    }
    .overlay(alignment: .bottom) {
      ZStack {
        if verdict == .allowed {
          Text("Drop pages here")
            .font(.system(size: 12, weight: .medium))
            .foregroundColor(theme.accent.highlighted(.mild))
            .frame(maxWidth: .infinity)
            .frame(height: 36)
            // The card's own colour behind the words (lit with the card), so the list's last rows don't show through.
            .background {
              let pill = RoundedRectangle(cornerRadius: Metrics.tabRowCornerRadius, style: .continuous)
              pill.fill(theme.background).overlay(pill.fill(theme.accent.opacity(isTarget ? 0.12 : 0)))
            }
            .padding(10)
            .allowsHitTesting(false)
            .transition(.opacity)
        }
      }
      .animationWrapper(Self.raiseAnimation, value: verdict)
    }
    .clipShape(shape)
    .contentShape(shape)
    .dewPointerStyle(state.dragging == nil ? .link : nil)
    // Every move, not only its entry: a hover held back while the pointer rested counts once it moves on the card.
    // Pointer action: none — raises the card under the pointer
    .onContinuousHover { phase in
      if case .active = phase { state.hover(workspace.id, true) } else { state.hover(workspace.id, false) }
    }
    // The emboss as a layer of its own over the card, so its animation stays on it: its shadow is kept outside the
    // card's shape and its light on top, the pixels `embossed()` on the card draws.
    .overlay {
      let embossed = raised && verdict != .allowed
      Color.clear
        .embossed(embossed, cornerRadius: radius)
        .allowsHitTesting(false)
        .animationWrapper(Self.raiseAnimation, value: embossed)
    }
    // The lift under it (the emboss's own shadow is a row's, too slight under a card) and the step back from a page it
    // refuses: scoped to these two effects, which change only with the raise, the verdict and the appearance.
    .animation(animationPolicy(Self.raiseAnimation)) { card in
      card
        .shadow(color: .black.opacity(raised ? (colorScheme == .dark ? 0.35 : 0.1) : 0), radius: 7, y: 3)
        .opacity(refuses ? 0.45 : 1)
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(accessibilityTitle)
    .uiAnchor("workspaceOverview.card.\(workspace.id.uuidString)")
  }

  /// A card's raise and verdict (above), at the app's length and gated by its animation preference (`AnimationPolicy`).
  static let raiseAnimation: Animation = .easeOut(duration: 0.15)

  private var accessibilityTitle: String {
    var parts = [workspace.displayTitle, "\(card.pageCount) \("page".pluralize(count: card.pageCount))"]
    if card.isCurrent { parts.append("current workspace") }
    if workspace.isPrivate { parts.append("incognito") }
    if state.app.isShownInAnotherWindow(workspace) { parts.append("in another window") }
    return parts.joined(separator: ", ")
  }

  // MARK: Header

  private var header: some View {
    let elsewhere = state.app.isShownInAnotherWindow(workspace)
    return Button { state.open(workspace) } label: {
     VStack(alignment: .leading, spacing: 3) {
      // The sidebar's workspace title (`WorkspaceTitleView`): the hat and glasses first on an incognito one, the name,
      // its icon right after it with nothing behind; how many pages underneath.
      HStack(spacing: 5) {
        if workspace.isPrivate {
          DewImage.symbol(.incognito)
            .font(.system(size: 14))
            .foregroundColor(Color.primary.opacity(0.8))
            .frame(height: Metrics.workspaceTitleIconSize)
            .accessibilityLabel("Incognito")
        }
        Text(workspace.displayTitle)
          .font(.system(size: 15, weight: .semibold))
          .kerning(0.1)
          .foregroundColor(Color.primary.opacity(state.drawFlag(workspace.id).pointed ? 1 : 0.9))
          .lineLimit(1)
          .truncationMode(.tail)
        if !(workspace.isPrivate && workspace.icon == Workspace.incognitoIcon) {
          WorkspaceIconOrGlyph(workspace: workspace, glyphSize: 14 * 4 / 3) {
            SidebarIconView(icon: workspace.workspaceIcon, font: .system(size: 14), size: Metrics.workspaceTitleIconSize,
                            ignoreSizeForIcons: true, imageCornerRadius: 4, maxGlyphWidth: Metrics.workspaceTitleIconSize + 6)
          }
            .frame(height: Metrics.workspaceTitleIconSize)
        }
        Spacer(minLength: 0)
      }
      HStack(spacing: 5) {
        Text("\(card.pageCount) \("page".pluralize(count: card.pageCount))")
          .font(.caption.weight(.medium))
          .foregroundColor(Color.secondary.opacity(0.8))
        if let profile = profileName { chip(profile, symbol: "person.crop.circle") }
        if elsewhere { chip("In another window", symbol: "macwindow.on.rectangle").dewToolTip("Opens in its window") }
      }
      .lineLimit(1)
    }
     // The name's first letter on the page icons' edge, as in the sidebar.
     .padding(.horizontal, 15)
     .padding(.top, 12)
     .padding(.bottom, 10)
     .contentShape(Rectangle())
    }
    .buttonStyle(WorkspaceOverviewLabelButtonStyle())
    .accessibilityLabel("Open \(workspace.displayTitle)")
    .e2eFrame("workspaceOverview.header.\(workspace.id.uuidString)")
  }

  /// The profile's name, for a workspace on another one than Personal (when there is more than one).
  private var profileName: String? {
    let library = state.app.library
    guard !workspace.isPrivate, workspace.profileID != nil, library.profiles.count > 1 else { return nil }
    return library.profile(of: workspace).name
  }

  private func chip(_ title: String, symbol: String) -> some View {
    HStack(spacing: 3) {
      Image(systemName: symbol).font(.system(size: 8, weight: .semibold))
      Text(title).font(.system(size: 10.5, weight: .medium))
    }
    .foregroundColor(.secondary)
    .padding(.horizontal, 5)
    .frame(height: 16)
    .background(Capsule().fill(Color.primary.opacity(colorScheme == .dark ? 0.09 : 0.06)))
  }

  // MARK: Pages

  @ViewBuilder private var list: some View {
    if !drawsRows {
      Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
    } else if card.hidesPages {
      placeholder(title: "\(card.pageCount) incognito \("page".pluralize(count: card.pageCount))",
                  text: "Open this workspace to see its pages", custom: .incognito)
    } else if card.rows.isEmpty {
      placeholder(title: "No pages yet", text: nil, custom: nil)
    } else if searching {
      ScrollViewReader { proxy in
        scrollableRows.modifier(WorkspaceOverviewRowReveal(state: state, workspace: workspace.id, proxy: proxy))
      }
    } else {
      scrollableRows
    }
  }

  private var scrollableRows: some View {
    WorkspaceOverviewFadingScroll(axis: .vertical, leading: Self.fadeTop, trailing: Self.fadeBottom) {
      // The rows a card shows at rest are kept built; only those further down are lazy. A lazy list let go of its rows
      // while the strip had the card out of view and built them again as it came back: each card came in empty for a
      // frame or two, and the strip's frame waited for it (wso-speed, 2026-11-16).
      VStack(alignment: .leading, spacing: 2) {
        ForEach(Array(card.rows.prefix(Self.keptRows).enumerated()), id: \.element.id) { index, row in
          rowView(row).modifier(WorkspaceOverviewRowGlide(index: index, shown: !glides || glided))
        }
        if card.rows.count > Self.keptRows {
          LazyVStack(alignment: .leading, spacing: 2) {
            ForEach(card.rows.dropFirst(Self.keptRows)) { row in
              rowView(row)
            }
          }
        }
      }
      .modifier(WorkspaceOverviewRowsHover(state: state, workspace: workspace, searching: searching))
      .padding(.horizontal, 8)
      .padding(.bottom, 10)
      .frame(maxWidth: .infinity, minHeight: listHeight, alignment: .top)
      // The pages come in from the top down, the first time they're drawn (`WorkspaceOverviewFan`). Only then: rows first
      // drawn without it (the pointer held) stay shown when the card is drawn again later.
      .onAppear {
        if glides, !glided { state.rowGlides += 1 }
        glided = true
      }
      // A click inside the list's scroll view never reaches the card's button around it: behind the rows, as tall as
      // the list's view at least, a button of its own takes the room under and between them.
      .background {
        Button { state.open(workspace) } label: { Color.clear.contentShape(Rectangle()) }
          .buttonStyle(WorkspaceOverviewCardButtonStyle())
          .accessibilityHidden(true)
      }
    }
    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
  }

  private func placeholder(title: String, text: String?, custom: DewSymbol?) -> some View {
    VStack(spacing: 5) {
      if let custom { DewImage.symbol(custom).font(.system(size: 22)).foregroundColor(.secondary).padding(.bottom, 2) }
      Text(title).font(.body.weight(.medium)).foregroundColor(Color.primary.opacity(0.7))
      if let text { Text(text).font(.caption).foregroundColor(.secondary).multilineTextAlignment(.center) }
    }
    .padding(.horizontal, 16)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  @ViewBuilder private func rowView(_ row: WorkspaceOverview.Row) -> some View {
    switch row.kind {
    case .page(let tab):
      let page = WorkspaceOverviewPageRow(state: state, tab: tab, row: row, moveTargets: moveTargets)
      if searching { page.id(row.id) } else { page }
    case .folder(let folder, let pages):
      HStack(spacing: 8) {
        folderIcon(folder)
          .frame(width: Metrics.faviconSize, height: Metrics.faviconSize)
        Text(folder.displayName).fontWeight(.medium).lineLimit(1)
        Text("\(pages)").font(.caption).foregroundColor(.secondary)
        Spacer(minLength: 0)
      }
      .foregroundColor(Color.primary.opacity(0.8))
      .padding(.horizontal, 8)
      .frame(height: 30)
      .padding(.top, 4)
      .accessibilityElement(children: .combine)
      .accessibilityLabel("Folder \(folder.displayName), \(pages) \("page".pluralize(count: pages))")
    case .divider(let divider):
      label(divider.name.isEmpty ? "Divider" : divider.name, color: theme.accent.opacity(0.9))
        .padding(.leading, WorkspaceOverviewPageRow.folderIndent)
    case .label:
      label("Side", symbol: "rectangle.righthalf.inset.fill", color: theme.accentAlt)
    }
  }

  @ViewBuilder private func folderIcon(_ folder: PageFolder) -> some View {
    if let icon = folder.icon, icon.isSingleEmoji {
      Text(verbatim: icon).font(.system(size: 12))
    } else {
      Image(systemName: folder.icon ?? "folder.fill").font(.system(size: 12, weight: .medium)).foregroundColor(theme.accent)
    }
  }

  private func label(_ title: String, symbol: String? = nil, color: Color) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 5) {
      Text(title).lineLimit(1)
      if let symbol { Image(systemName: symbol).font(.system(size: 10, weight: .medium)) }
      Spacer(minLength: 0)
    }
    .font(.system(size: 12, weight: .semibold))
    .foregroundColor(color)
    .padding(.horizontal, 8)
    .frame(height: 24)
    .padding(.top, 4)
  }
}

/// A page's row on a card: its icon and title (one step in for a subpage, one more in a folder), its lock, and a mark
/// while it's out in a mini-window. A matching row opens its page. Other rows open the workspace, and a drag or
/// "Move to" moves the page to another card.
struct WorkspaceOverviewPageRow: View {
  let state: WorkspaceOverviewState
  let tab: BrowserTab
  let row: WorkspaceOverview.Row
  let moveTargets: [Workspace]
  @Environment(Palette.self) private var palette: Palette?

  static let subpageIndent: CGFloat = 16
  static let folderIndent: CGFloat = 14
  /// How many times a row's body has been evaluated (the search spec counts them while the pointer picks rows).
  static var bodies = 0

  var body: some View {
    let _ = Self.bodies += 1
    let dragged = state.dragging?.tabID == tab.id
    let canMove = WorkspaceOverview.canMove(tab)
    let shape = RoundedRectangle(cornerRadius: Metrics.tabRowCornerRadius, style: .continuous)
    let poppedOut = tab.liveState.miniWindowID != nil
    let highlighted = row.isSearchMatch && state.pageFlag(tab.id).highlighted
    // A button with the drag on its label, as the sidebar's rows are (`TabRowView`): a button takes the click that also
    // brings the window forward, which a bare tap gesture doesn't get.
    Button { state.open(tab, matchesSearch: row.isSearchMatch) } label: {
     HStack(spacing: 8) {
      WorkspaceOverviewFavicon(tab: tab)
      WorkspaceOverviewRowTitle(state: state, tab: tab, isContext: row.isContext)
      Spacer(minLength: 0)
      if poppedOut {
        Image(systemName: "pip").font(.system(size: 11)).foregroundColor(.secondary)
          .dewToolTip("In a mini-window")
      }
      if tab.locked {
        Image(systemName: "lock.fill").font(.system(size: 10)).foregroundColor(.secondary)
      }
    }
    .font(.system(size: 13))
    .padding(.leading, 8 + (row.isSubpage ? Self.subpageIndent : 0) + (row.folderID != nil ? Self.folderIndent : 0))
    .padding(.trailing, 8)
    .frame(height: 32)
    .frame(maxWidth: .infinity, alignment: .leading)
     // At once, also as a card rises with it (its raise eases only the card's own look): a fill fading in behind the
     // pointer read as lag.
     .background { if highlighted { shape.fill(CommandTheme(palette).accent.opacity(0.25)) } }
     .contentShape(shape)
     // Only starts the drag: the state follows the pointer from there (`WorkspaceOverviewState.beginDrag`).
     // Pointer action: page-drag-to-workspace
     .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .global).onChanged { state.beginDrag(tab, at: $0.location) },
              isEnabled: canMove)
    }
    // No pointer of its own: the card's covers its rows (and gives none while a page is dragged).
    .buttonStyle(WorkspaceOverviewLabelButtonStyle(dims: false, pointer: false))
    .opacity(dragged ? 0.35 : 1)
    // Pointer action: page-drag-to-workspace
    .contextMenu {
      if canMove {
        // What the move allows for this page (`verdict`): a hub page whose chat's workspace is incognito now is private.
        let targets = moveTargets.filter {
          $0 !== tab.workspace && WorkspaceOverview.verdict(moving: tab, to: $0, in: state.app.library) == .allowed
        }
        Menu("Move to") {
          ForEach(targets) { target in
            Button(target.titleWithIcon()) { state.move(tab.id, to: target.id) }
          }
        }
        .disabled(targets.isEmpty)
      }
    }
    .accessibilityLabel(accessibilityTitle)
    .accessibilityAddTraits(highlighted ? .isSelected : [])
    .modifier(WorkspaceOverviewMatchHover(state: state, tab: tab, isMatch: row.isSearchMatch))
    .modifier(WorkspaceOverviewRowProbe(tab: tab))
  }

  /// The pages whose rows carry an E2E probe view (nil: every row's). The speed test keeps each card's first row's only:
  /// the probe is a view of its own per row, which the shipped app doesn't have.
  static var probedPages: Set<UUID>?

  private var host: String? {
    guard let host = tab.url?.host(), !host.isEmpty else { return nil }
    return host
  }

  private var accessibilityTitle: String {
    var parts = [WorkspaceOverview.title(of: tab)]
    if let host { parts.append(host) }
    if tab.locked { parts.append("locked") }
    if row.isSubpage { parts.append("subpage") }
    return parts.joined(separator: ", ")
  }
}

/// A row or a card's name as a button: its label as drawn, a little lighter while pressed (`dims`; a page's row stays as
/// it is, as a pressed row would read as that page picked).
private struct WorkspaceOverviewLabelButtonStyle: ButtonStyle {
  var dims = true
  /// Its own pointing hand (a card's name; a row has the card's).
  var pointer = true

  @ViewBuilder func makeBody(configuration: Configuration) -> some View {
    let label = configuration.label.opacity(dims && configuration.isPressed ? 0.75 : 1)
    if pointer { label.dewButtonPointer() } else { label }
  }
}

/// A searching card's list scrolls to the page the keys highlight on it. Only this modifier reads the highlighted page:
/// read in the list's reader, every searching card's list was made again at each move of the highlight, the pointer's
/// across its rows included.
private struct WorkspaceOverviewRowReveal: ViewModifier {
  let state: WorkspaceOverviewState
  let workspace: UUID
  let proxy: ScrollViewProxy

  func body(content: Content) -> some View {
    content.onChange(of: state.highlightedPage, initial: true) { _, page in
      // Not to a row the pointer picked: it's under the pointer already.
      guard let page, state.highlight == workspace, !state.highlightByPointer else { return }
      proxy.scrollTo(page.uuidString, anchor: .center)
    }
  }
}

/// A matching page's row during a search takes the highlight when the pointer moves on it
/// (`WorkspaceOverviewState.hoverPage`). Other rows, and every row while nothing is typed, have no hover of their own
///, so the pointer crossing the strip doesn't check each row.
private struct WorkspaceOverviewMatchHover: ViewModifier {
  let state: WorkspaceOverviewState
  let tab: BrowserTab
  let isMatch: Bool

  @ViewBuilder func body(content: Content) -> some View {
    if isMatch, let workspace = tab.workspace?.id {
      // Every move, not only its entry: a row that came under a resting pointer counts once the pointer moves on it.
      // Pointer action: none — moves the search highlight to the matching page under the pointer
      content.onContinuousHover { phase in
        if case .active = phase { state.hoverPage(tab.id, on: workspace) }
      }
    } else {
      content
    }
  }
}

/// A card's page rows during a search, the gaps between them included: whether the pointer is on them decides whether a
/// highlighted page holds (`WorkspaceOverviewState.hoverRows`). One hover for the card's rows, not one a row. The gaps
/// take the pointer (and a click, which goes to the workspace as the room under the rows does) from a button behind
/// the rows, so crossing from row to row never leaves them.
private struct WorkspaceOverviewRowsHover: ViewModifier {
  let state: WorkspaceOverviewState
  let workspace: Workspace
  let searching: Bool

  @ViewBuilder func body(content: Content) -> some View {
    if searching {
      content
        .background {
          Button { state.open(workspace) } label: {
            Color.clear.contentShape(Rectangle())
          }
          .buttonStyle(WorkspaceOverviewCardButtonStyle())
          .accessibilityHidden(true)
        }
        // Pointer action: none — tells the search whether the pointer is on this card's page rows
        .onContinuousHover { phase in
          if case .active = phase { state.hoverRows(workspace.id, true) } else { state.hoverRows(workspace.id, false) }
        }
    } else {
      content
    }
  }
}

/// A row's E2E probe (`e2eFrame`), unless the speed test left this page out (`WorkspaceOverviewPageRow.probedPages`).
private struct WorkspaceOverviewRowProbe: ViewModifier {
  let tab: BrowserTab

  @ViewBuilder func body(content: Content) -> some View {
    if WorkspaceOverviewPageRow.probedPages?.contains(tab.id) == false {
      content
    } else {
      content.e2eFrame("workspaceOverview.page.\(tab.id.uuidString)")
    }
  }
}

/// A page's title on its row. Its whole title shows in a tooltip while the row cuts it off or shows another name, as in
/// the sidebar's rows, on the card under the pointer: a reveal on every row gave each card's fill a hover, three states
/// and a tooltip of its own per row. Only this view reads the
/// card's pointer, so the pointer coming onto a card makes its titles again, not its rows.
private struct WorkspaceOverviewRowTitle: View {
  let state: WorkspaceOverviewState
  let tab: BrowserTab
  let isContext: Bool

  var body: some View {
    let shown = WorkspaceOverview.title(of: tab)
    let title = Text(shown)
      .lineLimit(1)
      .truncationMode(.tail)
      .foregroundColor(isContext ? .secondary : Color.primary.opacity(0.82))
    if let id = tab.workspace?.id, state.drawFlag(id).pointed {
      title.dewToolTipReveal(tab.title ?? tab.urlString, shown: shown, font: .system(size: 13))
    } else {
      title
    }
  }
}

/// A whole card as a button: drawn as it is (it rises under the pointer instead; `dewPointerStyle` on the card gives the
/// pointing hand, none while a page is dragged).
private struct WorkspaceOverviewCardButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View { configuration.label }
}

/// A page's icon on its row, as the sidebar's rows find it (`FaviconLoader.rowImage`: an incognito page's from this Mac
/// only), read from what's cached: the sheet opens no page to get one.
private struct WorkspaceOverviewFavicon: View {
  let tab: BrowserTab
  @Environment(\.faviconLoader) private var loader

  var body: some View {
    let size = Metrics.faviconSize
    if let emoji = tab.liveState.pageReport?.emoji {
      Text(verbatim: emoji).font(.system(size: 13)).frame(width: size, height: size)
    } else {
      switch loader.rowIcon(engineImage: tab.liveState.faviconImage, faviconURL: tab.faviconURL, pageURL: tab.url,
                            isPrivate: tab.isPrivatePage) {
      case .image(let image):
        Image(nsImage: image)
          .resizable()
          .interpolation(.high)
          .frame(width: size, height: size)
          .smoothCornerRadius(3.2)
      case .loading:
        FaviconPlaceholder(size: size)
      case .none:
        // As the sidebar's rows: the Dew mark.
        DewMarkImage(size: size)
      }
    }
  }
}

/// A page row's part in its card's glide (`WorkspaceOverviewFan`): hidden and a little up until its card's pages glide
/// in, then in place over `glideRowDuration`, `glideRowDelay` after the row above it, at the app's length.
private struct WorkspaceOverviewRowGlide: ViewModifier {
  let index: Int
  let shown: Bool

  func body(content: Content) -> some View {
    content
      .opacity(shown ? 1 : 0)
      .offset(y: shown ? 0 : -WorkspaceOverviewFan.glideRise)
      .animation(.easeOut(duration: Motion.duration(WorkspaceOverviewFan.glideRowDuration))
        .delay(Motion.duration(WorkspaceOverviewFan.glideRowDelay) * Double(index)), value: shown)
  }
}
