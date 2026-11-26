import AppKit
import DewCore
import SwiftUI

// SwiftUI's side of PageHoverCardController (PageHoverCardController.swift): the card's view, kept apart so the AppKit
// twin compiles the controller without SwiftUI.

extension PageHoverCardController {
  /// The card's view for its window; `resized` hears its content's size as it changes.
  func makeCardContent(resized: @escaping @MainActor (CGSize) -> Void) -> NSView {
    let hosting = NSHostingView(rootView: PageHoverCardBubble(model: model, app: app, palette: app.palette, resized: resized))
    hosting.sizingOptions = []
    hosting.setAccessibilityElement(false)
    return hosting
  }

  /// A change to the card's content that fades in (the next row's content as the card moves over, the picture once it's
  /// decoded).
  func fadeCardContent(_ change: () -> Void) {
    // motion: at the app's length already — `PageHoverCardTiming` is scaled where it's defined
    withAnimation(.easeOut(duration: PageHoverCardTiming.fadeIn)) { change() }
  }

  /// The card's size for `info`, as it's drawn (`PageHoverCardBody.measure`).
  func measureCard(_ info: PageHoverCardInfo, cornerRadius: CGFloat) -> CGSize {
    PageHoverCardBody.measure(info, cornerRadius: cornerRadius)
  }
}

/// The card in its window: the tooltips' glass at a floating card's corner, filling the window (so it follows the
/// window as it moves over to the next row), the content on it from its top.
struct PageHoverCardBubble: View {
  let model: PageHoverCardModel
  let app: AppState
  let palette: Palette
  let resized: @MainActor (CGSize) -> Void

  var body: some View {
    let radius = PageHoverCardMetrics.cornerRadius(windowCornerRadius: app.layout.windowCornerRadius)
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    ZStack(alignment: .topLeading) {
      DewToolTipBackground(cornerRadius: radius)
      ZStack(alignment: .topLeading) {
        if let tab = model.tab {
          PageHoverCardBody(info: PageHoverCardInfo(tab: tab, app: app, picture: PageHoverCardController.picture(of: tab, app: app),
                                                    side: model.side,
                                                    sidePicture: model.side.flatMap { PageHoverCardController.picture(of: $0, app: app) }),
                            image: model.image, sideImage: model.sideImage, pages: model.side.map { (tab, $0) },
                            cornerRadius: radius)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { resized($0) }
            .id(tab.id)
            // The next row's content comes in as the card moves over; the last row's goes at once.
            .transition(.asymmetric(insertion: .opacity, removal: .identity))
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .clipShape(shape)
    }
    .padding(PageHoverCardMetrics.pad)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .environment(palette)
    .environment(\.colorScheme, palette.resolvedColorScheme)
    .accessibilityHidden(true)
  }
}

/// The card's content: the picture from the page's top, inset 6 pt, its corners concentric with the card's; then the
/// title (13 pt, up to 3 lines), "site · when" and the state's word under it (11 pt).
struct PageHoverCardBody: View {
  let info: PageHoverCardInfo
  let image: CGImage?
  var sideImage: CGImage? = nil
  /// A pair's two pages, for the icon of one without a picture.
  var pages: (main: BrowserTab, side: BrowserTab)? = nil
  let cornerRadius: CGFloat

  private typealias M = PageHoverCardMetrics

  var body: some View {
    if let side = info.side { split(side) } else { single }
  }

  /// A pair's card: the two pictures side by side, each page's title and site under its own, as the split screen shows
  /// them (2026-11-25).
  private func split(_ side: PageHoverCardInfo.Side) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      if let height = info.splitPictureHeight {
        HStack(spacing: M.splitGap) {
          tile(height: height, image: image, background: info.pictureBackground, hasPicture: info.mainHasPicture,
               page: pages?.main)
          tile(height: height, image: sideImage, background: side.pictureBackground, hasPicture: info.sideHasPicture,
               page: pages?.side)
        }
        .padding([.horizontal, .top], M.pictureInset)
      }
      HStack(alignment: .top, spacing: M.splitGap + 2 * (M.textInset - M.pictureInset)) {
        names(info.title, info.site)
        names(side.title, side.site)
      }
      .padding(.horizontal, M.textInset)
      .padding(.top, info.splitPictureHeight == nil ? M.textInset : M.textInset - 2)
      .padding(.bottom, M.textInset)
    }
    .frame(width: M.width, alignment: .leading)
    .fixedSize(horizontal: false, vertical: true)
  }

  /// Half a pair's card: the page's picture, or with none its icon, large, on the card's faint tile.
  @ViewBuilder
  private func tile(height: CGFloat, image: CGImage?, background: RGBA?, hasPicture: Bool, page: BrowserTab?) -> some View {
    if hasPicture || page == nil {
      picture(height: height, width: M.splitPictureWidth, image: image, background: background)
    } else if let page {
      let shape = RoundedRectangle(cornerRadius: M.pictureCornerRadius(cardCornerRadius: cornerRadius), style: .continuous)
      ZStack {
        shape.fill(Color.primary.opacity(0.06))
        TabFaviconView(tab: page, size: M.splitIconSize, cornerRadius: 7)
      }
      .frame(width: M.splitPictureWidth, height: height)
      .overlay(shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
    }
  }

  /// One page's title (two lines) and site, in a pair's card.
  private func names(_ title: String, _ site: String?) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(verbatim: title)
        .font(.system(size: 12))
        .foregroundStyle(Color.primary)
        .lineLimit(2)
        .truncationMode(.tail)
        .fixedSize(horizontal: false, vertical: true)
      if let site {
        Text(verbatim: site)
          .font(.system(size: 11))
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.middle)
      }
    }
    .frame(maxWidth: .infinity, alignment: .topLeading)
  }

  private var single: some View {
    // The picture first, then the title under it.
    VStack(alignment: .leading, spacing: 0) {
      if let height = info.pictureHeight {
        picture(height: height, width: M.pictureWidth, image: image, background: info.pictureBackground)
          .padding([.horizontal, .top], M.pictureInset)
      }
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: info.title)
          .font(.system(size: 13))
          .foregroundStyle(Color.primary)
          .lineLimit(M.titleLines)
          .truncationMode(.tail)
          .multilineTextAlignment(.leading)
          .fixedSize(horizontal: false, vertical: true)
        if info.site != nil || info.when != nil {
          subtitle
            .font(.system(size: 11))
            .lineLimit(1)
            .truncationMode(.middle)
        }
        if let state = info.state {
          HStack(spacing: 5) {
            Image(systemName: state.symbol)
              .font(.system(size: 12))
            Text(state.text)
              .font(.system(size: 11))
          }
          .foregroundStyle(.secondary)
          .padding(.top, 2)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, M.textInset)
      .padding(.top, info.pictureHeight == nil ? M.textInset : M.textInset - 2)
      .padding(.bottom, M.textInset)
    }
    .frame(width: M.width, alignment: .leading)
    .fixedSize(horizontal: false, vertical: true)
  }

  /// "site · when", the dot quieter than the two facts it splits (the folder peek's).
  private var subtitle: Text {
    switch (info.site, info.when) {
    case let (site?, when?):
      Text(verbatim: site).foregroundColor(.secondary) + Text(verbatim: " · ").foregroundColor(.primary.opacity(0.35))
        + Text(verbatim: when).foregroundColor(.secondary)
    case let (site?, nil): Text(verbatim: site).foregroundColor(.secondary)
    case let (nil, when?): Text(verbatim: when).foregroundColor(.secondary)
    case (nil, nil): Text(verbatim: "")
    }
  }

  private func picture(height: CGFloat, width: CGFloat, image: CGImage?, background: RGBA?) -> some View {
    let shape = RoundedRectangle(cornerRadius: M.pictureCornerRadius(cardCornerRadius: cornerRadius), style: .continuous)
    return ZStack(alignment: .top) {
      Rectangle().fill(background.map { Color(rgba: $0) } ?? Color.primary.opacity(0.06))
      if let image {
        Image(decorative: image, scale: 1)
          .resizable()
          .interpolation(.high)
          .aspectRatio(contentMode: .fill)
          // From the page's top-left: half a pair's card, a page's left side shows, where its text starts.
          .frame(width: width, height: height, alignment: .topLeading)
          .transition(.opacity)
      }
    }
    .frame(width: width, height: height, alignment: .topLeading)
    .clipShape(shape)
    .overlay(shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
  }

  /// The card's size for `info`, as it's drawn (the picture's slot is the same with or without the picture decoded).
  @MainActor
  static func measure(_ info: PageHoverCardInfo, cornerRadius: CGFloat) -> CGSize {
    let controller = NSHostingController(rootView: PageHoverCardBody(info: info, image: nil, cornerRadius: cornerRadius))
    let size = controller.sizeThatFits(in: CGSize(width: M.width, height: 10_000))
    return CGSize(width: M.width, height: size.height.rounded(.up))
  }
}

// MARK: - Row buttons

extension View {
  /// The pointer on this button of `tab`'s row keeps the page's card away: the button's tooltip has that place.
  func pageRowButtonHover(_ tab: BrowserTab, app: AppState) -> some View {
    onHover { inside in
      if inside {
        app.sidebar.pageButtonHoverID = tab.id
      } else if app.sidebar.pageButtonHoverID == tab.id {
        app.sidebar.pageButtonHoverID = nil
      }
    }
  }
}
