import Foundation

/// What a Release build (and its ReleaseE2E twin) takes from its own arguments for Chromium. Developer tools that open
/// the browser to other programs (a debugging port, pipe or address, extensions loaded from a folder) are for Debug
/// builds; every other Chromium switch reaches Chromium only when it's on `chromiumAllowed` (or `chromiumAllowedValues`,
/// with an allowed value). Dew's own switches are read from the arguments as before (`LaunchOptions`): this decides only
/// what goes on to Chromium (`EngineWiring`).
public enum ReleaseSwitches {
  /// Chromium switches a Release build passes on: those Dew's own launches give an optimized build (the E2E and perf
  /// runners' backgrounding switches, fake capture devices, muted audio). None of them opens the browser to another
  /// program or turns a protection off.
  public static let chromiumAllowed: Set<String> = [
    "disable-backgrounding-occluded-windows", "disable-renderer-backgrounding", "disable-background-timer-throttling",
    "use-fake-device-for-media-stream", "mute-audio",
  ]

  /// Chromium switches a Release build passes on only with these values, each item of a comma-separated list being one
  /// of them: the component updater without its background downloader (dev copies and self-tests run beside another
  /// copy, whose downloader shares the bundle id's session) and its quicker first check.
  /// Never another value: `url-source=` would point the updater at another server.
  public static let chromiumAllowedValues: [String: Set<String>] = [
    "component-updater": ["disable-background-downloads", "fast-update"],
  ]

  /// Whether a Release build passes `name` (with `value`) on to Chromium.
  public static func passes(_ name: String, _ value: String?) -> Bool {
    if chromiumAllowed.contains(name) { return true }
    guard let values = chromiumAllowedValues[name], let value, !value.isEmpty else { return false }
    return value.split(separator: ",", omittingEmptySubsequences: false).allSatisfy { values.contains(String($0)) }
  }

  /// Launch switches that would run pages outside Chromium's sandbox: Chromium's own and the engine harness's
  /// `--no-sandbox-helpers`. Never on `chromiumAllowed`.
  public static let sandboxOff: Set<String> = ["no-sandbox", "no-sandbox-helpers", "disable-gpu-sandbox", "single-process"]

  /// Developer tools that open the browser to other programs, named in the log when a Release build ignores them.
  public static let developerTools: Set<String> = ["remote-debugging-port", "remote-debugging-pipe",
                                                   "remote-debugging-address", "remote-allow-origins", "load-extension",
                                                   "disable-extensions-except"]

  /// What the engine gets from a launch's arguments.
  public struct Engine: Equatable, Sendable {
    public var remoteDebuggingPort: Int?
    public var unpackedExtensions: [URL]
    public var chromiumSwitches: [String: String?]

    public init(remoteDebuggingPort: Int?, unpackedExtensions: [URL], chromiumSwitches: [String: String?]) {
      self.remoteDebuggingPort = remoteDebuggingPort
      self.unpackedExtensions = unpackedExtensions
      self.chromiumSwitches = chromiumSwitches
    }
  }

  /// `asked` as a Release build takes it: no debugging port, no extensions from a folder, and only the allowed
  /// Chromium switches. `ignored`: the developer tools and sandbox switches it left out; `notPassed`: the other
  /// switches Chromium doesn't get (Dew's own among them, which Dew still reads). Both sorted, for the log.
  /// `release: false` (a Debug build) keeps everything.
  public static func filtering(_ asked: Engine, release: Bool) -> (kept: Engine, ignored: [String], notPassed: [String]) {
    guard release else { return (asked, [], []) }
    let dropped = asked.chromiumSwitches.filter { !passes($0.key, $0.value) }.map(\.key)
    var ignored = dropped.filter { developerTools.contains($0) || sandboxOff.contains($0) }
    if asked.remoteDebuggingPort != nil { ignored.append("remote-debugging-port") }
    if !asked.unpackedExtensions.isEmpty { ignored.append("load-extension") }
    let kept = Engine(remoteDebuggingPort: nil, unpackedExtensions: [],
                      chromiumSwitches: asked.chromiumSwitches.filter { passes($0.key, $0.value) })
    return (kept, ignored.sorted(), dropped.filter { !ignored.contains($0) }.sorted())
  }
}
