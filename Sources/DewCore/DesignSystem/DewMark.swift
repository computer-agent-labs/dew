import CoreGraphics

/// The Dew mark: the app icon picked in Settings › App icon without its rounded-square tile, just its art (the sun and
/// the glass wave), in the icon's own colours, its Light look on a light surface and its Dark look on a dark one
/// (`Dew mark/dew_mark*.imageset`, made from the icons' own layers and tiles by `scripts/dew-mark-art.py`).
/// It stands for any page with no icon of its own, Dew's own pages and websites alike, in full colour for both: in
/// the sidebar's rows, the workspace overview, the sign-in window's preview; and above
/// "Sign in to Dew".
public enum DewMark {
  /// An `IconSpec` fallback (or `.symbol`) that `IconGlyph` draws as the Dew mark: a page's icon in Lazy Search and the
  /// command bar when it has none (`LazySearchOptionsBuilder.pageIcon`). As an image's fallback it shows once the
  /// image is known to be missing (`CommandImageCache.foundNothing`); before that, the quiet `FaviconPlaceholder`.
  public static let fallbackSymbol = "dew.mark"
  /// Up to this size (points) the small picture, made for a 15-18 pt row, is drawn; above it the big one.
  static let smallUpTo: CGFloat = 24
}
