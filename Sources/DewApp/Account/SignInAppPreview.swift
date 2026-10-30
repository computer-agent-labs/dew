import AppKit
import DewCore
import SwiftUI

/// The app on the sign-in card: an example profile's window, rebuilt from the app's own parts at their real
/// sizes (`Metrics`, `AppletGrid`, the sidebar's rows), drawn at full size and scaled to fit what it's given, on glass.
/// Every favicon is real and in colour (`Sign-in preview` in the asset catalog); only the web page is a picture, a
/// render of Airbnb's Lisbon page at this page's size. The live rows (`TabRowView`, the applet tiles) need the window's
/// `AppState`, so this draws its own, as the approved mock did.
struct SignInAppPreview: View {
  var body: some View {
    GeometryReader { proxy in
      let size = PreviewWindow.size
      let scale = min(proxy.size.width / size.width, proxy.size.height / size.height)
      PreviewWindow()
        .scaleEffect(scale, anchor: .topLeading)
        .frame(width: size.width * scale, height: size.height * scale, alignment: .topLeading)
        .background { SignInGlass(cornerRadius: 16 * scale, shadow: true) }
        .signInReveal(.preview)
        .frame(width: proxy.size.width, height: proxy.size.height)
    }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}

/// The preview's colours, by appearance.
private struct PreviewTheme {
  let dark: Bool
  var text: Color { dark ? .white.opacity(0.88) : .black.opacity(0.85) }
  var muted: Color { dark ? .white.opacity(0.45) : .black.opacity(0.42) }
  var icon: Color { dark ? .white.opacity(0.6) : .black.opacity(0.55) }
  /// The selected page's embossed pill and the lit workspace (the accent from the page: Airbnb's rose).
  var selected: Color { dark ? Color(red: 0.36, green: 0.19, blue: 0.23) : Color(red: 0.98, green: 0.84, blue: 0.86) }
  var tile: Color { dark ? Color(red: 37 / 255, green: 38 / 255, blue: 44 / 255) : .white.opacity(0.72) }
  var folderCard: Color { dark ? .white.opacity(0.05) : .black.opacity(0.045) }
  var page: Color { dark ? Color(red: 0.12, green: 0.12, blue: 0.14) : .white }
  var pageBar: Color { dark ? Color(red: 0.16, green: 0.16, blue: 0.18) : Color(red: 0.965, green: 0.96, blue: 0.955) }
}

/// A favicon of the example profile (`signin-fav-<name>`), clipped as the sidebar clips them.
private struct PreviewFavicon: View {
  let name: String
  var size: CGFloat = Metrics.faviconSize

  var body: some View {
    Image("signin-fav-\(name)")
      .resizable()
      .interpolation(.high)
      .frame(width: size, height: size)
      .clipShape(RoundedRectangle(cornerRadius: Metrics.faviconCornerRadius * size / Metrics.faviconSize, style: .continuous))
  }
}

/// The selected page and the applet tiles: light just inside the top edge, a shadow past the bottom and right edges.
private struct PreviewEmbossed: View {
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
  let favicon: String
  let title: String
  var locked = false
  var selected = false
  /// The favicon's centre from the pill's left edge: a page's (`Metrics.tabContentInset` + half a favicon), 20 in a
  /// folder's card.
  var iconX: CGFloat = Metrics.tabContentInset + Metrics.faviconSize / 2
  /// A subpage: the parent's dots, then its favicon `Metrics.subTabIndent` further in.
  var child = false

  var body: some View {
    let indent = child ? Metrics.subTabIndent : 0
    ZStack(alignment: .leading) {
      if selected { PreviewEmbossed(fill: theme.selected) }
      if child {
        Text(verbatim: "⁚").font(.system(size: 13, weight: .bold)).foregroundStyle(theme.muted).offset(x: iconX - 3)
      }
      PreviewFavicon(name: favicon).offset(x: iconX + indent - Metrics.faviconSize / 2)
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

/// The example window at its real size: the title bar's row, the workspaces, the applets, the workspace's title and
/// pages (a folder among them), and the page card.
private struct PreviewWindow: View {
  static let size = CGSize(width: 880, height: 860)
  /// The sidebar's page column: the window's default sidebar less the workspace column and its margins.
  private static let columnWidth: CGFloat = 247
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let t = PreviewTheme(dark: colorScheme == .dark)
    ZStack(alignment: .topLeading) {
      titleBar(t)
      workspaces(t)
      applets(t)
      // The workspace's title, then its pages.
      HStack(spacing: 6) {
        Text(verbatim: "Home").font(.system(size: 15, weight: .medium)).foregroundStyle(t.text)
        Text(verbatim: "🏠").font(.system(size: 15))
      }
      .frame(height: Metrics.workspaceTitleHeight)
      .offset(x: 69, y: 153.5)
      .signInReveal(.previewTitle)
      pages(t).frame(width: Self.columnWidth).offset(x: 60, y: 200.5)
      page(t).signInReveal(.page).offset(x: 316, y: 9)
    }
    .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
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
      ForEach(Array(["🏠", "💼", "📚"].enumerated()), id: \.offset) { index, icon in
        Text(verbatim: icon).font(.system(size: 21)).frame(width: tile, height: tile)
          .background {
            if index == 0 { RoundedRectangle(cornerRadius: 10, style: .continuous).fill(t.selected.opacity(0.9)) }
          }
          .signInReveal(.workspace(index))
      }
      Image(systemName: "plus").font(.system(size: 15, weight: .medium)).foregroundStyle(t.muted).frame(width: tile, height: tile)
        .signInReveal(.workspacePlus)
    }
    .offset(x: 11, y: 49)
  }

  /// The applets: two rows of three tiles (`AppletGrid`).
  private func applets(_ t: PreviewTheme) -> some View {
    let tileWidth = AppletGrid.tileWidth(columns: 3, width: Self.columnWidth)
    return VStack(spacing: AppletGrid.rowSpacing) {
      ForEach(Array([["gmail", "calendar", "slack"], ["notion", "figma", "spotify"]].enumerated()), id: \.offset) { r, row in
        HStack(spacing: AppletGrid.columnSpacing(columns: 3)) {
          ForEach(Array(row.enumerated()), id: \.offset) { c, name in
            ZStack {
              PreviewEmbossed(fill: t.tile)
              PreviewFavicon(name: name, size: 18)
            }
            .frame(width: tileWidth, height: AppletGrid.tileHeight)
            .signInReveal(.applet(r * 3 + c))
          }
        }
      }
    }
    .offset(x: 60, y: 47.5)
  }

  private func pages(_ t: PreviewTheme) -> some View {
    VStack(spacing: 0) {
      PreviewPageRow(theme: t, favicon: "chatgpt", title: "ChatGPT", locked: true).signInReveal(.row(0, folder: false))
      PreviewPageRow(theme: t, favicon: "youtube", title: "YouTube", locked: true).signInReveal(.row(1, folder: false))
      PreviewPageRow(theme: t, favicon: "pinterest", title: "Pinterest", locked: true).signInReveal(.row(2, folder: false))
      // A folder: its row, then its pages on a card, in line with its icon.
      VStack(spacing: 0) {
        ZStack(alignment: .leading) {
          Image(systemName: "arrowtriangle.down.fill").font(.system(size: 9)).foregroundStyle(t.muted).offset(x: 13)
          Text(verbatim: "✈️").font(.system(size: 15)).offset(x: 38)
          Text(verbatim: "Lisbon trip").font(.system(size: 15, weight: .semibold)).foregroundStyle(t.text).offset(x: 65)
        }
        .frame(height: Metrics.tabRowPitch)
        .frame(maxWidth: .infinity, alignment: .leading)
        VStack(spacing: 0) {
          PreviewPageRow(theme: t, favicon: "airbnb", title: "Lisbon · Stays · Airbnb", selected: true, iconX: 20)
          PreviewPageRow(theme: t, favicon: "flights", title: "SFO → LIS · Google Flights", iconX: 20)
          PreviewPageRow(theme: t, favicon: "timeout", title: "51 best things to do in Lisbon", iconX: 20)
        }
        // The same 4 pt around each pill on every side (the rows' own 2 pt above and below, plus 2), so the card's edges
        // sit as far from the pills as the pills sit from each other; corners concentric with the pills' (10 + 4).
        .padding(.vertical, 2)
        .padding(.horizontal, 4)
        .background { PreviewCarvedCard(fill: t.folderCard, dark: t.dark, cornerRadius: Metrics.tabRowCornerRadius + 4) }
        .padding(.leading, 27.5 - 4)
      }
      .signInReveal(.row(3, folder: true))
      PreviewPageRow(theme: t, favicon: "verge", title: "The Verge").signInReveal(.row(4, folder: false))
      PreviewPageRow(theme: t, favicon: "nytcooking", title: "NYT Cooking").signInReveal(.row(5, folder: false))
      PreviewPageRow(theme: t, favicon: "nytcooking", title: "Pastéis de nata", child: true).signInReveal(.row(6, folder: false))
      PreviewPageRow(theme: t, favicon: "unsplash", title: "Unsplash").signInReveal(.row(7, folder: false))
      HStack(spacing: 0) {
        Image(systemName: "plus").font(.system(size: 15)).foregroundStyle(t.muted).frame(width: 15).padding(.leading, 10)
        Text(verbatim: "New Page").font(.system(size: 15)).foregroundStyle(t.muted).padding(.leading, 10)
      }
      .frame(height: Metrics.tabRowPitch)
      .frame(maxWidth: .infinity, alignment: .leading)
      .signInReveal(.row(8, folder: false))
    }
  }

  /// The page: its card, its top bar, and the site.
  private func page(_ t: PreviewTheme) -> some View {
    let width: CGFloat = 556, height: CGFloat = 843, bar: CGFloat = 40
    return VStack(spacing: 0) {
      ZStack {
        HStack(spacing: 6) {
          PreviewFavicon(name: "airbnb", size: 14)
          Text(verbatim: "Airbnb | Lisbon - Vacation Rentals & Places to Stay").font(.system(size: 13)).foregroundStyle(t.icon).lineLimit(1)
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
      Image("signin-page-airbnb")
        .resizable()
        .interpolation(.high)
        .aspectRatio(contentMode: .fill)
        .frame(width: width, height: height - bar, alignment: .top)
        .clipped()
    }
    .frame(width: width, height: height, alignment: .top)
    .background(t.page)
    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
  }
}
