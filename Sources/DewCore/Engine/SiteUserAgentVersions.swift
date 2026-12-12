import Foundation

/// The full builds the "User agent" setting's Chrome, Edge and Mobile choices report in their client hints
/// (`SiteUserAgent.metadata`), per Chromium major: the latest real build of that major of Edge for Mac, Chrome for Mac and
/// Chrome for Android, from Microsoft's and Google's public release feeds (edgeupdates.microsoft.com/api/products,
/// versionhistory.googleapis.com), stable, else beta or dev of that major. A major never borrows another's build, and a
/// build is never made up: a major missing here reports the engine's own Chromium build, as before the table.
///
/// Refresh it whenever the engine moves (part of every engine move): the engine's major, and the builds of it
/// Microsoft and Google ship now. Nothing is fetched on the user's Mac.
public enum SiteUserAgentVersions {
  public struct Builds: Equatable, Sendable {
    public var edgeMac: String?
    public var chromeMac: String?
    public var chromeAndroid: String?
    public init(edgeMac: String?, chromeMac: String?, chromeAndroid: String?) {
      self.edgeMac = edgeMac
      self.chromeMac = chromeMac
      self.chromeAndroid = chromeAndroid
    }
  }

  /// 158 as of 2026-12-12: its Edge is 158's last stable (Edge went to 159 on 2026-12-10). 159 as of 2026-12-07: its
  /// Edge is its beta (no 159 stable then).
  public static let byMajor: [Int: Builds] = [
    158: Builds(edgeMac: "158.0.4370.61", chromeMac: "158.0.8127.110", chromeAndroid: "158.0.8127.125"),
    159: Builds(edgeMac: "159.0.4402.43", chromeMac: "159.0.8154.59", chromeAndroid: "159.0.8154.58"),
  ]

  /// `build` when it is of `major` (a full four-part version), else nil.
  static func of(_ major: Int, _ build: String?) -> String? {
    guard let build, build.split(separator: ".").count == 4, build.hasPrefix("\(major).") else { return nil }
    return build
  }

  public static func edgeMac(major: Int) -> String? { of(major, byMajor[major]?.edgeMac) }
  public static func chromeMac(major: Int) -> String? { of(major, byMajor[major]?.chromeMac) }
  public static func chromeAndroid(major: Int) -> String? { of(major, byMajor[major]?.chromeAndroid) }
}
