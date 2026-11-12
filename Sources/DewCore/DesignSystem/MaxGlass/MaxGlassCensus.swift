import AppKit
import QuartzCore

/// A perf run's proof of what it drew: with `--dew-glass-census=<file>`, every
/// backdrop layer in every Dew window (its filters, sample scale, size in pixels, group, whether it's on) and the arm, written as one JSON line
/// 3, 8 and 15 s after launch and every 30 s after, so a perf result can show its arm is what its name says and how many pixels
/// WindowServer was asked to sample. In today's app too (not only the twin), so the control arm can show its layers;
/// it does nothing without the launch argument.
@MainActor
public enum MaxGlassCensus {
  public static func startIfAsked() {
    guard let path = ProcessInfo.processInfo.arguments.last(where: { $0.hasPrefix("--dew-glass-census=") })?
      .dropFirst("--dew-glass-census=".count), !path.isEmpty else { return }
    let url = URL(fileURLWithPath: String(path))
    for delay in [3.0, 8.0, 15.0] { DispatchQueue.main.asyncAfter(deadline: .now() + delay) { write(to: url) } }
    Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in MainActor.assumeIsolated { write(to: url) } }
  }

  static func write(to url: URL) {
    var layers: [[String: Any]] = []
    var sampled = 0.0
    var walked = 0
    var kinds: [String: Int] = [:]   // glass-like layer classes seen (backdrop, SDF, portal), to check the walk sees them
    for window in NSApp.windows where window.isVisible {
      guard let top = window.contentView?.superview?.layer ?? window.contentView?.layer else { continue }
      let backing = window.backingScaleFactor
      walk(top, walked: &walked, kinds: &kinds) { layer in
        let scale = (layer.value(forKey: "scale") as? Double) ?? 1
        let enabled = (layer.value(forKey: "enabled") as? Bool) ?? true
        let size = layer.bounds.size
        let pixels = Double(size.width * size.height * backing * backing) * scale * scale
        if enabled { sampled += pixels }
        layers.append([
          "window": window.windowNumber,
          "filters": (layer.filters ?? []).map { String(describing: $0) },
          "scale": scale,
          "points": [Double(size.width), Double(size.height)],
          "sampledPixels": Int(pixels),
          "group": (layer.value(forKey: "groupName") as? String) ?? "",
          "enabled": enabled,
          "windowServerAware": (layer.value(forKey: "windowServerAware") as? Bool) ?? false,
        ])
      }
    }
    let line: [String: Any] = ["time": Date().timeIntervalSince1970, "arm": arm, "backdrops": layers.count,
                               "sampledPixels": Int(sampled), "walkedLayers": walked, "kinds": kinds,
                               "windows": NSApp.windows.filter(\.isVisible).map { "\($0.windowNumber) \(Int($0.frame.width))x\(Int($0.frame.height)) \(type(of: $0))" },
                               "layers": layers]
    guard let data = try? JSONSerialization.data(withJSONObject: line) else { return }
    if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
    guard let handle = try? FileHandle(forWritingTo: url) else { return }
    handle.seekToEndOfFile()
    handle.write(data + Data("\n".utf8))
    try? handle.close()
  }

  private static var arm: String {
    #if DEW_MAX_GLASS
    MaxGlass.arm
    #else
    "DewMaxGlass=0"
    #endif
  }

  private static func walk(_ layer: CALayer, walked: inout Int, kinds: inout [String: Int], _ visit: (CALayer) -> Void) {
    walked += 1
    let name = NSStringFromClass(type(of: layer))
    if name.contains("Backdrop") || name.contains("SDF") || name.contains("Portal") || name.contains("Glass") { kinds[name, default: 0] += 1 }
    if layer.responds(to: NSSelectorFromString("setWindowServerAware:")) { visit(layer) }
    for sublayer in layer.sublayers ?? [] { walk(sublayer, walked: &walked, kinds: &kinds, visit) }
    if let mask = layer.mask { walk(mask, walked: &walked, kinds: &kinds, visit) }
  }
}
