import AppKit
import DewCore
import SwiftUI

/// The app on the sign-in card: the example profile's window (`SetupPreviewSpec.example`).
struct SignInAppPreview: View {
  var body: some View { SetupAppPreview(spec: .example) }
}

/// The app on the sign-in and setup card: a window rebuilt from the app's own parts at their real sizes (`Metrics`,
/// `AppletGrid`, the sidebar's rows), drawn at full size and scaled to fit what it's given, on glass. What it shows comes
/// from `spec`: the example profile (every favicon real and in colour, `Sign-in preview` in the asset catalog; only the
/// web page is a picture, a render of Airbnb's Lisbon page at this page's size), or the user's own library, plus what a
/// setup step marks on it. The live rows (`TabRowView`, the applet tiles) need the window's `AppState`, so this draws its
/// own, as the approved mock did.
struct SetupAppPreview: View {
  let spec: SetupPreviewSpec
  @Environment(\.signInIntroPlaying) private var introPlaying

  var body: some View {
    GeometryReader { proxy in
      let size = SetupPreviewSpec.windowSize
      let scale = min(proxy.size.width / size.width, proxy.size.height / size.height)
      // Zoomed on `spec.focus` (Pick your apps): the window drawn larger, moved so the focus fills the same frame. Animated
      // with the page's change, as the window's other parts are.
      let focus = spec.focus ?? CGRect(origin: .zero, size: size)
      let zoom = min(size.width / focus.width, size.height / focus.height)
      PreviewWindow(spec: spec)
        .scaleEffect(scale * zoom, anchor: .topLeading)
        .offset(x: -focus.minX * scale * zoom, y: -focus.minY * scale * zoom)
        .frame(width: size.width * scale, height: size.height * scale, alignment: .topLeading)
        // Cut to the window, so the zoomed window stays in its frame; not while the sign-in intro plays, whose page rises
        // from a little past the window's foot.
        .clipShape(RoundedRectangle(cornerRadius: 16 * scale, style: .continuous).inset(by: introPlaying ? -40 * scale : 0))
        .background {
          ZStack {
            SignInGlass(cornerRadius: 16 * scale, shadow: true)
            // Magic: the window's glass takes the page's colour.
            if let tint = spec.frameTint { RoundedRectangle(cornerRadius: 16 * scale, style: .continuous).fill(tint) }
            // Custom: the theme's own frame, as the window draws it.
            if let theme = spec.customTheme {
              CustomThemeSwatch(theme: theme).clipShape(RoundedRectangle(cornerRadius: 16 * scale, style: .continuous))
            }
          }
        }
        .signInReveal(.preview)
        .frame(width: proxy.size.width, height: proxy.size.height)
    }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}

/// The preview's colours, by appearance.
struct PreviewTheme {
  let dark: Bool
  var text: Color { dark ? .white.opacity(0.88) : .black.opacity(0.85) }
  var muted: Color { dark ? .white.opacity(0.45) : .black.opacity(0.42) }
  var icon: Color { dark ? .white.opacity(0.6) : .black.opacity(0.55) }
  /// The selected page's embossed pill and the lit workspace (the accent from the page: Airbnb's rose).
  var selected: Color { dark ? Color(red: 0.36, green: 0.19, blue: 0.23) : Color(red: 0.98, green: 0.84, blue: 0.86) }
  var folderCard: Color { dark ? .white.opacity(0.05) : .black.opacity(0.045) }
  var page: Color { dark ? Color(red: 0.12, green: 0.12, blue: 0.14) : .white }
  var pageBar: Color { dark ? Color(red: 0.16, green: 0.16, blue: 0.18) : Color(red: 0.965, green: 0.96, blue: 0.955) }
}

/// A favicon in the preview, clipped as the sidebar clips them: a bundled one (`signin-fav-<name>`), a page's (the app's
/// favicon cache, else Google's service for the site, as the sidebar's rows), or Dew's.
struct PreviewFavicon: View {
  let icon: SetupPreviewSpec.Icon
  var size: CGFloat = Metrics.faviconSize
  @Environment(\.faviconLoader) private var loader
  @Environment(\.colorScheme) private var colorScheme

  /// Favicons that vanish on dark glass (a dark mark on no plate): a small white plate under them in dark.
  private static let darkInk: Set<String> = ["verge", "perplexity", "x", "github", "notion"]

  init(_ icon: SetupPreviewSpec.Icon, size: CGFloat = Metrics.faviconSize) {
    self.icon = icon
    self.size = size
  }

  /// A bundled one by name.
  init(name: String, size: CGFloat = Metrics.faviconSize) {
    self.init(.asset(name), size: size)
  }

  var body: some View {
    let plate = colorScheme == .dark && needsPlate
    let shape = RoundedRectangle(cornerRadius: Metrics.faviconCornerRadius * size / Metrics.faviconSize, style: .continuous)
    image
      .frame(width: plate ? size * 0.78 : size, height: plate ? size * 0.78 : size)
      .frame(width: size, height: size)
      .background { if plate { shape.fill(.white) } }
      .clipShape(shape)
  }

  private var needsPlate: Bool {
    switch icon {
    case .asset(let name): return Self.darkInk.contains(name)
    case .site(let page, _): return SetupPreviewSpec.bundledFavicon(for: page).map(Self.darkInk.contains) ?? false
    case .dew: return false
    }
  }

  @ViewBuilder private var image: some View {
    switch icon {
    case .asset(let name):
      Image("signin-fav-\(name)").resizable().interpolation(.high)
    case .dew:
      if let mark = DewImage.nsImage(named: DewImage.markName(DewImage.logoChoice, points: size)) {
        Image(nsImage: mark).resizable().interpolation(.high).aspectRatio(1, contentMode: .fit).frame(width: size, height: size)
      }
    case let .site(page, favicon):
      if let image = loader.rowImage(engineImage: nil, faviconURL: favicon, pageURL: page, isPrivate: false) {
        Image(nsImage: image).resizable().interpolation(.high)
      } else {
        if let mark = DewImage.nsImage(named: DewImage.markName(DewImage.logoChoice, points: size)) {
          Image(nsImage: mark).resizable().interpolation(.high).aspectRatio(1, contentMode: .fit).frame(width: size, height: size)
        }
      }
    }
  }
}

/// The selected page: light just inside the top edge, a shadow past the bottom and right edges.
struct PreviewEmbossed: View {
  let fill: Color
  var cornerRadius: CGFloat = Metrics.tabRowCornerRadius

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    shape.fill(fill)
      .overlay {
        shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.55), .white.opacity(0)], startPoint: .top, endPoint: .center),
                           lineWidth: 1)
      }
      .shadow(color: .black.opacity(0.14), radius: 1.5, x: 0.5, y: 1)
  }
}

/// A folder's card, very slightly carved in (the emboss turned inside out): a soft shadow just inside its top and left
/// edges, and a thin light just inside its bottom edge.
private struct PreviewCarvedCard: View {
  let fill: Color
  let dark: Bool
  let cornerRadius: CGFloat

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    shape.fill(fill)
      .overlay {
        shape.stroke(Color.black.opacity(dark ? 0.55 : 0.13), lineWidth: 3)
          .blur(radius: 1.6)
          .offset(x: 0.6, y: 1.1)
          .mask(shape)
      }
      .overlay {
        shape.strokeBorder(LinearGradient(colors: [.white.opacity(0), .white.opacity(dark ? 0.09 : 0.6)], startPoint: .center,
                                          endPoint: .bottom), lineWidth: 0.75)
      }
  }
}

/// A page's row: its pill (embossed when selected), favicon, title and lock.
private struct PreviewPageRow: View {
  let theme: PreviewTheme
  let favicon: SetupPreviewSpec.Icon
  let title: String
  var locked = false
  var selected = false
  /// The favicon's centre from the pill's left edge: a page's (`Metrics.tabContentInset` + half a favicon), 20 in a
  /// folder's card.
  var iconX: CGFloat = Metrics.tabContentInset + Metrics.faviconSize / 2
  /// A subpage: the parent's dots, then its favicon `Metrics.subTabIndent` further in.
  var child = false
  var selectedFill: Color

  var body: some View {
    let indent = child ? Metrics.subTabIndent : 0
    ZStack(alignment: .leading) {
      if selected { PreviewEmbossed(fill: selectedFill) }
      if child {
        Text(verbatim: "⁚").font(.system(size: 13, weight: .bold)).foregroundStyle(theme.muted).offset(x: iconX - 3)
      }
      PreviewFavicon(favicon).offset(x: iconX + indent - Metrics.faviconSize / 2)
      Text(verbatim: title).font(.system(size: 15)).foregroundStyle(theme.text).lineLimit(1)
        .padding(.leading, iconX + indent + 17.5).padding(.trailing, locked ? 34 : 10)
      if locked {
        Image(systemName: "lock.fill").font(.system(size: 11, weight: .medium)).foregroundStyle(theme.muted)
          .frame(maxWidth: .infinity, alignment: .trailing).padding(.trailing, 14)
      }
    }
    .frame(height: Metrics.tabPillHeight)
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.vertical, (Metrics.tabRowPitch - Metrics.tabPillHeight) / 2)
  }
}

/// A workspace's icon: an emoji, or an SF Symbol's name.
struct PreviewWorkspaceIcon: View {
  let icon: String
  var size: CGFloat = 21

  var body: some View {
    if icon.unicodeScalars.allSatisfy({ $0.isASCII }), NSImage(systemSymbolName: icon, accessibilityDescription: nil) != nil {
      Image(systemName: icon).font(.system(size: size * 0.8))
    } else {
      Text(verbatim: icon).font(.system(size: size))
    }
  }
}

/// The app window at its real size, as `spec` says: the title bar's row, the workspaces, the applets, the workspace's
/// title and pages (folders among them), the page card, then what a step marks on it.
struct PreviewWindow: View {
  let spec: SetupPreviewSpec
  /// The sidebar's page column: the window's default sidebar less the workspace column and its margins.
  private static let columnWidth: CGFloat = 247
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let t = PreviewTheme(dark: colorScheme == .dark)
    let size = SetupPreviewSpec.windowSize
    ZStack(alignment: .topLeading) {
      titleBar(t)
      workspaces(t)
      applets(t)
      // The workspace's title, then its pages.
      HStack(spacing: 6) {
        Text(verbatim: spec.title).font(.system(size: 15, weight: .medium)).foregroundStyle(t.text).lineLimit(1)
        if let icon = spec.titleIcon { PreviewWorkspaceIcon(icon: icon, size: 15) }
      }
      .frame(width: Self.columnWidth - 18, height: Metrics.workspaceTitleHeight, alignment: .leading)
      .offset(x: 69, y: 153.5)
      .signInReveal(.previewTitle)
      pages(t).frame(width: Self.columnWidth).offset(x: 60, y: 200.5)
      page(t).signInReveal(.page).offset(x: 316, y: 9)
      if let toast = spec.toast { self.toast(toast, t) }
      highlights
      // Over the whole window, sidebar too, where the app opens it (`SetupPreviewSpec.lazySearchFrame`).
      if case .lazySearch(let search) = spec.overlay {
        PreviewLazySearch(search: search, theme: t, selection: accent(t))
          .frame(width: size.width, height: size.height)
          .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
      }
      if case .dock(let icon) = spec.overlay {
        PreviewDock(icon: icon)
          .frame(width: size.width, height: size.height)
          .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
      }
      if case .defaultBrowserAlert(let current) = spec.overlay {
        DefaultBrowserAlert(current: current)
          .frame(width: size.width, height: size.height)
          .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
      }
    }
    .frame(width: size.width, height: size.height, alignment: .topLeading)
    // While macOS asks, the window blurs under its note, as behind a sheet. Only then: a blur, even at 0, draws the whole
    // preview offscreen.
    .modifier(PreviewBlur(on: spec.overlay == .macOSAsking))
    .overlay {
      if spec.overlay == .macOSAsking {
        MacOSAskingOverlay()
          .frame(width: size.width, height: size.height)
          .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
      }
    }
  }

  private func accent(_ t: PreviewTheme) -> Color {
    (t.dark ? spec.accentDark : nil) ?? spec.accent ?? t.selected
  }

  /// The app's own stoplights, the sidebar toggle, clean-up and Lazy Search.
  private func titleBar(_ t: PreviewTheme) -> some View {
    ZStack(alignment: .topLeading) {
      HStack(spacing: Metrics.stoplightSpacing) {
        ForEach([Color(red: 1, green: 77 / 255, blue: 112 / 255), Color(red: 1, green: 150 / 255, blue: 56 / 255),
                 Color(red: 146 / 255, green: 114 / 255, blue: 1)], id: \.self) {
          Circle().fill($0).frame(width: Metrics.stoplightSize, height: Metrics.stoplightSize)
        }
      }
      .offset(x: 15, y: 22)
      .signInReveal(.previewStoplights)
      Group {
        Image(systemName: "sidebar.left").font(.system(size: 16)).foregroundStyle(t.icon).frame(width: 30, height: 30).offset(x: 82, y: 13)
        Image(systemName: "tornado").font(.system(size: 15)).foregroundStyle(t.icon).frame(width: 30, height: 30).offset(x: 237, y: 13)
        Image(systemName: "magnifyingglass").font(.system(size: 16)).foregroundStyle(t.icon).frame(width: 30, height: 30).offset(x: 275, y: 13)
      }
      .signInReveal(.previewToolbar)
    }
  }

  /// The workspaces' column: 38 pt tiles, 44 apart, the current one lit, then "+".
  private func workspaces(_ t: PreviewTheme) -> some View {
    let tile = Metrics.workspaceTileSize
    return VStack(spacing: Metrics.workspaceTilePitch - tile) {
      ForEach(Array(spec.workspaces.enumerated()), id: \.offset) { index, icon in
        PreviewWorkspaceIcon(icon: icon).foregroundStyle(t.icon).frame(width: tile, height: tile)
          .background {
            if index == 0 { RoundedRectangle(cornerRadius: 10, style: .continuous).fill(accent(t).opacity(0.9)) }
          }
          .signInReveal(.workspace(index))
      }
      // The rail's "+" makes room for the workspaces' badge when they're marked.
      Image(systemName: "plus").font(.system(size: 15, weight: .medium)).foregroundStyle(t.muted).frame(width: tile, height: tile)
        .opacity(spec.badges && spec.highlights.contains(where: \.isWorkspaces) ? 0 : 1)
        .signInReveal(.workspacePlus)
    }
    .offset(x: 11, y: 49)
  }

  /// The applets: two rows of three tiles (`AppletGrid`); an empty place is a carved well, or a dashed "+" waiting for a
  /// pick.
  private func applets(_ t: PreviewTheme) -> some View {
    let tileWidth = AppletGrid.tileWidth(columns: 3, width: Self.columnWidth)
    return VStack(spacing: AppletGrid.rowSpacing) {
      ForEach(0..<2, id: \.self) { row in
        HStack(spacing: AppletGrid.columnSpacing(columns: 3)) {
          ForEach(0..<3, id: \.self) { column in
            let index = row * 3 + column
            let icon = spec.applets.indices.contains(index) ? spec.applets[index] : nil
            Group {
              if let icon {
                // The app's own tile (`AppletTileSurface`): the light chip over the sidebar's glass, in the applets' emboss.
                ZStack {
                  RoundedRectangle(cornerRadius: Metrics.tabRowCornerRadius, style: .continuous)
                    .fill(Color.white.opacity(t.dark ? 0.06 : 0.42))
                    .embossed()
                  PreviewFavicon(icon, size: 18)
                }
              } else if spec.dashedEmpty {
                // A free spot: its well with a "+".
                PreviewCarvedCard(fill: t.folderCard, dark: t.dark, cornerRadius: Metrics.tabRowCornerRadius)
                  .overlay { Image(systemName: "plus").font(.system(size: 15, weight: .medium)).foregroundStyle(t.muted) }
              } else {
                PreviewCarvedCard(fill: t.folderCard, dark: t.dark, cornerRadius: Metrics.tabRowCornerRadius)
              }
            }
            .frame(width: tileWidth, height: AppletGrid.tileHeight)
            .signInReveal(.applet(index))
          }
        }
      }
    }
    .offset(x: 60, y: 47.5)
  }

  private func pages(_ t: PreviewTheme) -> some View {
    let fill = accent(t)
    return VStack(spacing: 0) {
      ForEach(Array(spec.items.enumerated()), id: \.offset) { index, item in
        switch item {
        case let .page(icon, title, locked, selected, child):
          PreviewPageRow(theme: t, favicon: icon, title: title, locked: locked, selected: selected, child: child, selectedFill: fill)
            .signInReveal(.row(index, folder: false))
        case let .folder(icon, name, pages):
          // A folder: its row, then its pages on a card, in line with its icon.
          VStack(spacing: 0) {
            ZStack(alignment: .leading) {
              Image(systemName: "arrowtriangle.down.fill").font(.system(size: 9)).foregroundStyle(t.muted).offset(x: 13)
              Group {
                if let icon { PreviewWorkspaceIcon(icon: icon, size: 15) } else { Image(systemName: "folder").font(.system(size: 13)) }
              }
              .foregroundStyle(t.icon)
              .offset(x: 38)
              Text(verbatim: name).font(.system(size: 15, weight: .semibold)).foregroundStyle(t.text).lineLimit(1).offset(x: 65)
            }
            .frame(height: Metrics.tabRowPitch)
            .frame(maxWidth: .infinity, alignment: .leading)
            if !pages.isEmpty {
              VStack(spacing: 0) {
                ForEach(Array(pages.enumerated()), id: \.offset) { _, page in
                  if case let .page(icon, title, locked, selected, child) = page {
                    PreviewPageRow(theme: t, favicon: icon, title: title, locked: locked, selected: selected, iconX: 20, child: child,
                                   selectedFill: fill)
                  }
                }
              }
              // The same 4 pt around each pill on every side (the rows' own 2 pt above and below, plus 2), so the card's
              // edges sit as far from the pills as the pills sit from each other; corners concentric with the pills'.
              .padding(.vertical, 2)
              .padding(.horizontal, 4)
              .background { PreviewCarvedCard(fill: t.folderCard, dark: t.dark, cornerRadius: Metrics.tabRowCornerRadius + 4) }
              .padding(.leading, 27.5 - 4)
            }
          }
          .signInReveal(.row(index, folder: true))
        case .newPage:
          HStack(spacing: 0) {
            Image(systemName: "plus").font(.system(size: 15)).foregroundStyle(t.muted).frame(width: 15).padding(.leading, 10)
            Text(verbatim: "New Page").font(.system(size: 15)).foregroundStyle(t.muted).padding(.leading, 10)
            Spacer(minLength: 6)
            // Its key, in the shortcut mode Browse in peace has picked.
            if let keys = spec.newPageKeys {
              HStack(spacing: 3) {
                ForEach(keys, id: \.self) { key in
                  Text(verbatim: key).font(.system(size: 12, weight: .semibold, design: .rounded)).foregroundStyle(t.muted)
                    .padding(.horizontal, 5).frame(minWidth: 22, minHeight: 22)
                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(t.text.opacity(0.07)))
                }
              }
              .padding(.trailing, 10)
              .transition(.opacity)
            }
          }
          .frame(height: Metrics.tabRowPitch)
          .frame(maxWidth: .infinity, alignment: .leading)
          .signInReveal(.row(index, folder: false))
        }
      }
    }
  }

  /// The page: its card, its top bar, and the site (or Dew's new page, or Browse in peace's article).
  private func page(_ t: PreviewTheme) -> some View {
    let width: CGFloat = 556, height: CGFloat = 843, bar: CGFloat = 40
    let (icon, title): (SetupPreviewSpec.Icon, String) = switch spec.page {
    case let .image(_, pageIcon, pageTitle): (pageIcon, pageTitle)
    case .newPage: (.dew, "New Page")
    // A made-up blog's own mark (no real publisher's on a page with a spam ad).
    case .adDemo: (.asset("crumb"), PreviewAdPage.pageTitle)
    }
    return VStack(spacing: 0) {
      ZStack {
        HStack(spacing: 6) {
          PreviewFavicon(icon, size: 14)
          Text(verbatim: title).font(.system(size: 13)).foregroundStyle(t.icon).lineLimit(1)
        }
        .padding(.horizontal, 50)
        HStack {
          Image(systemName: "doc.plaintext").font(.system(size: 15))
          Spacer()
          Image(systemName: "link").font(.system(size: 14))
          Image(systemName: "sparkles").font(.system(size: 15)).padding(.leading, 12)
        }
        .foregroundStyle(t.icon)
        .padding(.horizontal, 16)
      }
      .frame(height: bar)
      .background(t.pageBar)
      .overlay { if let tint = spec.frameTint { Rectangle().fill(tint) } }
      switch spec.page {
      case .image(let asset, _, _):
        Image(asset)
          .resizable()
          .interpolation(.high)
          .aspectRatio(contentMode: .fill)
          .frame(width: width, height: height - bar, alignment: .top)
          .clipped()
      case .newPage:
        PreviewNewPage(theme: t, custom: spec.customTheme)
          .frame(width: width, height: height - bar)
          // Light only: the page quieter, so the step's ring reads first.
          .overlay { if spec.pageVeil > 0 && !t.dark { Color.white.opacity(spec.pageVeil) } }
      case .adDemo:
        PreviewAdPage(theme: t, blocked: spec.adBlocked)
          .frame(width: width, height: height - bar)
      }
    }
    .frame(width: width, height: height, alignment: .top)
    .background(t.page)
    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
  }

  /// A glass note over the top of the page ("Imported from Arc").
  private func toast(_ text: String, _ t: PreviewTheme) -> some View {
    let shape = Capsule()
    return HStack(spacing: 8) {
      Image(systemName: "checkmark.circle.fill").font(.system(size: 22)).foregroundStyle(Color.green)
      Text(verbatim: text).font(.system(size: 21, weight: .semibold)).foregroundStyle(t.text)
    }
    .padding(.horizontal, 18)
    .frame(height: 48)
    .background {
      shape.fill((t.dark ? Color(white: 0.24) : SetupColors.paper).opacity(t.dark ? 0.92 : 0.9))
        .liquidGlass(in: shape)
        .shadow(color: .black.opacity(0.22), radius: 14, y: 5)
    }
    .frame(width: 556)
    .offset(x: 316, y: 66)
  }

  /// The rings around what the step sets up, each with its badge touching it (`Highlight.badgeCenter`): green once it
  /// landed, keeping its symbol.
  private var highlights: some View {
    ForEach(Array(spec.highlights.enumerated()), id: \.offset) { _, highlight in
      let rect = highlight.rect
      PreviewHighlightRing(cornerRadius: highlight.isWorkspaces ? 12 : 14, done: spec.checkBadges)
        .frame(width: rect.width, height: rect.height)
        .offset(x: rect.minX, y: rect.minY)
      if spec.badges {
        let center = highlight.badgeCenter
        let size = SetupPreviewSpec.Highlight.badgeSize
        Image(systemName: highlight.badge)
          .font(.system(size: 13.5, weight: .heavy))
          .foregroundStyle(spec.checkBadges ? Color.white : SetupColors.onAccent)
          .frame(width: size, height: size)
          .background(Circle().fill(spec.checkBadges ? Color.green : SetupColors.accent))
          .overlay(Circle().strokeBorder(.white.opacity(0.9), lineWidth: 2))
          .shadow(color: .black.opacity(0.2), radius: 3, y: 1)
          .offset(x: center.x - size / 2, y: center.y - size / 2)
      }
    }
  }
}

/// The ring around what a setup step sets up: a soft glow and a 1.5 pt line, the brand's mandarin (green once it
/// landed). In dark, brighter and solid: at 65 % the orange went amber-brown and the green olive on the dark sidebar.
private struct PreviewHighlightRing: View {
  var cornerRadius: CGFloat = 14
  var done = false
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    let dark = colorScheme == .dark
    let color = done ? Color(red: 0.2, green: 0.78, blue: 0.35) : SetupColors.accent
    shape.strokeBorder(color.opacity(dark ? 1 : 0.65), lineWidth: 1.5)
      .shadow(color: color.opacity(0.3), radius: 6)
      .allowsHitTesting(false)
  }
}

/// Dew's new page: today's gradient (the new page's own, `NewPageBackdrop`), and nothing on it, as in the app
/// (a search box drawn in its middle doesn't exist there, and confused).
private struct PreviewNewPage: View {
  let theme: PreviewTheme
  /// The Custom theme's backdrop in place of the day's.
  var custom: CustomTheme?

  var body: some View {
    NewPageBackdropView(look: custom?.newPageLook(dark: theme.dark) ?? NewPageBackdrop.pick(on: Date()).look(dark: theme.dark))
      .clipped()
  }
}

/// The blur while macOS asks, applied only then.
private struct PreviewBlur: ViewModifier {
  let on: Bool
  func body(content: Content) -> some View {
    if on { content.blur(radius: 6) } else { content }
  }
}
