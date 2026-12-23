import Foundation

/// A fix the Dew team sends someone as a link (`https://dewbrowser.com/fix/<token>`).
/// Opened in Dew it offers **Follow** (told in What's new when the fix reaches the
/// person's usual updates) or **Get it early** (this account's Macs read Nightly until they have the fix, `FixWatches`).
/// Anyone with the link reads the same: never the PRs, reports or followers behind it.
public struct DewFix: Codable, Equatable, Sendable, Identifiable {
  /// Where the fix is: not out yet, out on Nightly only, or on stable (with everyone).
  public enum State: String, Codable, Sendable { case waiting, nightly, stable }
  /// How the account follows it: also trying its test build (`TestBuilds`).
  public enum Mode: String, Codable, Sendable { case follow, early, tryIt = "try" }

  /// A test build of the fix the Dew team made before it's out (`TestBuilds`). Anyone on a build that can try it sees
  /// its label and version; an account that tapped Try it now also gets its feed, the hand-over and the way-backs, and
  /// keeps them after Stop or the test build's end, to go back.
  public struct Preview: Codable, Equatable, Sendable {
    /// "0.0.289-preview.1", as About shows it.
    public var label: String
    public var version: String
    /// Dotted, as Sparkle compares it ("403.1").
    public var build: String
    /// The team ended it, or it lapsed: nobody new gets it, and Macs on it go back.
    public var ended: Bool
    public var feed: URL?
    /// The first Nightly build above it that carries the fix: the test build's feed offers it until Macs have it.
    public var handover: Int?
    /// Each feed's way-back version (`stable`, `beta`), or nil where it can't be made; missing while it isn't made yet.
    public var wayBack: [String: String?]?

    public init(label: String, version: String, build: String, ended: Bool = false, feed: URL? = nil, handover: Int? = nil,
                wayBack: [String: String?]? = nil) {
      self.label = label; self.version = version; self.build = build; self.ended = ended; self.feed = feed
      self.handover = handover; self.wayBack = wayBack
    }

  }

  public var token: String
  /// The page on dewbrowser.com.
  public var url: URL?
  /// The team's words for the problem ("Pages slow after sleep"), shown before the fix is out.
  public var title: String?
  /// The fix's What's new line, once it's out.
  public var note: String?
  public var version: String?
  /// The build that brings it; nil while it waits.
  public var build: Int?
  public var state: State
  /// How the account follows it (`/v1/me`'s `fixes`); nil where the answer isn't about the account's follows.
  public var mode: Mode?
  public var preview: Preview?
  /// An older Dew's Get it early brought this build: ask once whether to try the test build (`FixLinksStore.checkedIn`).
  public var ask: Bool

  public var id: String { token }

  public init(token: String, url: URL? = nil, title: String? = nil, note: String? = nil, version: String? = nil, build: Int? = nil,
              state: State, mode: Mode? = nil, preview: Preview? = nil, ask: Bool = false) {
    self.token = token; self.url = url; self.title = title; self.note = note; self.version = version; self.build = build
    self.state = state; self.mode = mode; self.preview = preview; self.ask = ask
  }

  enum CodingKeys: String, CodingKey { case token, url, title, note, version, build, state, mode, preview, ask }

  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    token = try c.decode(String.self, forKey: .token)
    let address = (try? c.decodeIfPresent(String.self, forKey: .url)) ?? nil
    url = address.flatMap { URL(string: $0) }
    title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? nil
    note = (try? c.decodeIfPresent(String.self, forKey: .note)) ?? nil
    version = (try? c.decodeIfPresent(String.self, forKey: .version)) ?? nil
    build = (try? c.decodeIfPresent(Int.self, forKey: .build)) ?? nil
    // A state a newer server knows and this app doesn't reads as not out yet: nothing moves for it.
    state = (try? c.decode(State.self, forKey: .state)) ?? .waiting
    mode = (try? c.decodeIfPresent(Mode.self, forKey: .mode)) ?? nil
    preview = (try? c.decodeIfPresent(Preview.self, forKey: .preview)) ?? nil
    ask = (try? c.decodeIfPresent(Bool.self, forKey: .ask)) ?? false
  }

  public func encode(to encoder: any Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(token, forKey: .token)
    try c.encodeIfPresent(url?.absoluteString, forKey: .url)
    try c.encodeIfPresent(title, forKey: .title)
    try c.encodeIfPresent(note, forKey: .note)
    try c.encodeIfPresent(version, forKey: .version)
    try c.encodeIfPresent(build, forKey: .build)
    try c.encode(state, forKey: .state)
    try c.encodeIfPresent(mode, forKey: .mode)
    try c.encodeIfPresent(preview, forKey: .preview)
    if ask { try c.encode(ask, forKey: .ask) }
  }

  /// An older Dew was told this fix is on Nightly so its Get it early would update it (the server marks the link
  /// `?update`): not the fix, so What's new never says it came.
  public var isUpdateOnly: Bool { url?.query?.split(separator: "&").contains("update") == true }

  /// This app has the fix: its build is at or past the fix's. Unknown (false) for a development build or a fix not out.
  public func isInstalled(currentBuild: Int?) -> Bool {
    guard let build, let currentBuild else { return false }
    return currentBuild >= build
  }

  /// The fix as the account follows it (`mode`).
  public func with(mode: Mode?) -> DewFix {
    var fix = self
    fix.mode = mode
    return fix
  }

  /// The line What's new and Settings show for it: the fix's note once it's out, else the team's title.
  public var line: String { note ?? title ?? "A fix from the Dew team" }

  /// The words for which fix it is, as a row's title in Settings and a toast's second line: the team's title, else its
  /// note (design rule T3: each starts a line, so it's in sentence case).
  public var name: String { title ?? note ?? "A fix from the Dew team" }

  /// One fix of a list, nil where this app can't read it (the rest of the list still reads).
  struct Lenient: Decodable {
    let value: DewFix?
    init(from decoder: any Decoder) throws { value = try? DewFix(from: decoder) }
  }
}

/// A fix link's token in an address Dew is given: `https://dewbrowser.com/fix/<token>` (a page's link, or one from
/// another app while Dew is the default browser) or `dew://fix/<token>` (the page's Open in Dew button).
public enum DewFixLink {
  /// The site the server makes the links on.
  public static let hosts: Set<String> = ["dewbrowser.com", "www.dewbrowser.com"]
  static let alphabet = Set("0123456789ABCDEFGHJKMNPQRSTVWXYZ")

  /// The token in `url`, or nil when it isn't a fix link.
  public static func token(in url: URL) -> String? {
    let scheme = url.scheme?.lowercased()
    let parts: [String]
    if scheme == "https", let host = url.host?.lowercased(), hosts.contains(host) {
      parts = url.path.split(separator: "/").map(String.init)
    } else if scheme == "dew", url.host?.lowercased() == "fix" {
      parts = ["fix"] + url.path.split(separator: "/").map(String.init)
    } else {
      return nil
    }
    guard parts.count == 2, parts[0].lowercased() == "fix" else { return nil }
    return normalize(parts[1])
  }

  /// As the server reads a token: Crockford's base32, 10 characters, I and L read as 1 and O as 0.
  public static func normalize(_ raw: String) -> String? {
    let token = raw.trimmingCharacters(in: .whitespaces).uppercased()
      .replacingOccurrences(of: "I", with: "1").replacingOccurrences(of: "L", with: "1").replacingOccurrences(of: "O", with: "0")
    return token.count == 10 && token.allSatisfy(alphabet.contains) ? token : nil
  }
}

extension DewAPIClient {
  /// `GET /v1/fixes/<token>` and the follow routes: the fix, and how this account follows it (nil: not, or signed out).
  public struct FixAnswer: Decodable, Sendable, Equatable {
    public var fix: DewFix
    public var following: DewFix.Mode?

    public init(fix: DewFix, following: DewFix.Mode?) { self.fix = fix; self.following = following }

    enum CodingKeys: String, CodingKey { case fix, following }

    public init(from decoder: any Decoder) throws {
      let c = try decoder.container(keyedBy: CodingKeys.self)
      fix = try c.decode(DewFix.self, forKey: .fix)
      following = (try? c.decodeIfPresent(DewFix.Mode.self, forKey: .following)) ?? nil
    }
  }

  /// `POST /v1/fixes/<token>/follow`'s refusals for a test build: ended, or as many accounts as it takes.
  public static func testBuildGone(_ error: Error) -> Bool {
    if case .http(let status, _)? = error as? DewAPIError { return status == 409 }
    return false
  }

  /// `GET /v1/fixes/<token>`: no sign-in needed; with one, `following` says how this account follows it. A token that
  /// isn't a link, or a link the team took back, is a 404.
  public func fix(_ fixToken: String, token: String?) async throws -> FixAnswer {
    try Self.decode(FixAnswer.self, try await send(request("GET", "/v1/fixes/\(fixToken)", token: token)))
  }

  /// `POST /v1/fixes/<token>/follow {mode}`: follow it, get it early, or try its test build. Once stable has it, getting
  /// it early is a follow; Stop from trying is a follow.
  public func followFix(_ fixToken: String, mode: DewFix.Mode, token: String) async throws -> FixAnswer {
    struct Body: Encodable { let mode: String }
    return try Self.decode(FixAnswer.self, try await send(json("POST", "/v1/fixes/\(fixToken)/follow", token: token, body: Body(mode: mode.rawValue))))
  }

  /// `DELETE /v1/fixes/<token>/follow`: stop following it.
  public func unfollowFix(_ fixToken: String, token: String) async throws -> FixAnswer {
    try Self.decode(FixAnswer.self, try await send(request("DELETE", "/v1/fixes/\(fixToken)/follow", token: token)))
  }
}
