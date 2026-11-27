import SwiftUI

/// A page's icon slot while its icon is still being looked for (`FaviconLoader.RowIcon.loading`): the old faint square
/// (`app.fill` at 10 %), so a site's row doesn't flash the Dew mark before its own icon arrives.
public struct FaviconPlaceholder: View {
  public var size: CGFloat

  public init(size: CGFloat) { self.size = size }

  public var body: some View {
    Image(systemName: "app.fill")
      .resizable()
      .frame(width: size, height: size)
      .opacity(0.1)
  }
}

/// The Dew mark (`DewMark`) where the app's live pick isn't at hand (`IconGlyph`'s `DewMark.fallbackSymbol`: Lazy
/// Search's and the command bar's pages): the pick as last applied (`DewImage.logoChoice`), shown when next drawn.
public struct DewMarkGlyph: View {
  var size: CGFloat
  var height: CGFloat?

  public init(size: CGFloat, height: CGFloat? = nil) {
    self.size = size
    self.height = height
  }

  public var body: some View {
    DewImage.mark(DewImage.logoChoice, points: size)
      .resizable()
      .interpolation(.high)
      .aspectRatio(1, contentMode: .fit)
      .frame(width: size, height: height ?? size)
  }
}
