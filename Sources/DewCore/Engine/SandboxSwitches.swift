import Foundation

/// Launch switches that would run pages outside Chromium's sandbox: Chromium's own (passed through from the app's
/// arguments) and the engine harness's `--no-sandbox-helpers`. A Release build ignores them (`EngineWiring`); only
/// development builds may turn the sandbox off.
public enum SandboxSwitches {
  public static let sandboxOff: Set<String> = ["no-sandbox", "no-sandbox-helpers", "disable-gpu-sandbox", "single-process"]

  /// `switches` without those that turn the sandbox off, and the names dropped (sorted).
  public static func keepingSandbox(_ switches: [String: String?]) -> (kept: [String: String?], dropped: [String]) {
    (switches.filter { !sandboxOff.contains($0.key) }, switches.keys.filter(sandboxOff.contains).sorted())
  }
}
