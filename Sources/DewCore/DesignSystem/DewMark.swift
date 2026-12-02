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
  /// Dew Agent's icon, the app icon the person picked (under its old name its icon was a sparkle): the catalog's old
  /// sparkle names still name it, so every surface that drew the sparkle (Lazy Search,
  /// the command bar, the agent picker, the top bar, the Agents hub, its chat rows, the setup chat) draws the mark.
  public static let agentSymbols: Set<String> = [fallbackSymbol, DewSymbol.dewAgent.rawValue, DewSymbol.dewAgentFilled.rawValue]
  /// Whether a symbol name draws as the Dew mark (`agentSymbols`).
  public static func drawsMark(_ name: String) -> Bool { agentSymbols.contains(name) }
  /// The mark's side for a glyph set at `pointSize`: a little over the font's size, as the sparkle's glyph filled it.
  public static func side(forPointSize pointSize: CGFloat) -> CGFloat { (pointSize * 1.15).rounded() }
  /// Up to this size (points) the small picture, made for a 15-18 pt row, is drawn; above it the big one.
  static let smallUpTo: CGFloat = 24
}
