import Foundation

/// Dew's own pages drawn natively in the page's place, with no browser (as New Page is): `dew://agents`, the coding
/// agents' past threads (Ask Dew's list has them now, so an address under it opens that). They're opened by Dew, never
/// loaded, and a page can't open one.
public enum NativePages {
  /// `dew://agents…`: the agents' `DewPage`.
  public nonisolated static func isNative(_ url: URL?) -> Bool {
    guard let url, BrowserTab.isInternal(url), let host = url.host()?.lowercased() else { return false }
    return host == "agents"
  }

  /// The past threads page.
  public nonisolated static let agentsURL = URL(string: "dew://agents")!

  /// A native page's title.
  public nonisolated static func title(_ url: URL?) -> String? {
    isNative(url) ? "Agent threads" : nil
  }
}
