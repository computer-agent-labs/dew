import Foundation

/// Which route draws what today's app draws with RenderBox (SwiftUI's private renderer): the New Page gradient
/// (`TwinGradientPath`) and the card shadow's slices (`TwinRenderBoxShadow`). One flag, `DEW_TWIN_RENDER`, read
/// once (19 Nov 2026):
/// - `public` (the default): public API only. The gradient is the twin's own Metal shader doing RenderBox's arithmetic; the
///   cards' shadow slice is the twin's own Metal port of RenderBox's GPU blur (`TwinBlurMetal`). The twin never
///   touches RenderBox: nothing opens its framework, looks up its classes
///   or makes its objects. (macOS 26.6.2 itself loads RenderBox into every AppKit process at startup, a 10-line AppKit app
///   included, so whether it's loaded proves nothing; `markTouched` is what the pixel suite checks.)
/// - `renderbox`: RenderBox itself (the gradient and the shadow), a named test arm only.
/// - `cg`: Core Graphics for the gradient (1-2 levels off), the twin's Accelerate Gaussian for the shadow (1-3 levels off).
///
/// Older names still work when `DEW_TWIN_RENDER` isn't set: `DEW_TWIN_GRADIENT=renderbox|public|cg` and
/// `DEW_TWIN_GRADIENT_PUBLIC=1` (now `public`). The launch line names the route (`render=…`, `TwinBuild.launchLine`);
/// the pixel suite's "twin: no RenderBox by default" test checks it isn't loaded.
enum TwinRenderPath: String {
  case renderbox, `public`, cg

  static let chosen: TwinRenderPath = {
    let env = ProcessInfo.processInfo.environment
    if let value = env["DEW_TWIN_RENDER"], let path = TwinRenderPath(rawValue: value) { return path }
    if let value = env["DEW_TWIN_GRADIENT"], let path = TwinRenderPath(rawValue: value) { return path }
    if env["DEW_TWIN_GRADIENT_PUBLIC"] == "1" { return .public }
    return .public
  }()

  /// Called by each of the twin's two ways into RenderBox (the gradient's and the shadow's class lookups) as it runs: the
  /// process environment then carries `DEW_TWIN_RENDERBOX_TOUCHED=<who>`, which the pixel suite's "twin: no RenderBox by
  /// default" test reads. Under the default it's never set.
  static func markTouched(_ who: String) {
    setenv("DEW_TWIN_RENDERBOX_TOUCHED", who, 1)
  }
}
