import Foundation

// TEMPORARY profiling aid (removed before commit): `--cmd-perf-trace=/path.log` appends timings.
public enum CmdPerfTrace {
  nonisolated(unsafe) static let handle: FileHandle? = {
    guard let arg = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--cmd-perf-trace=") }) else { return nil }
    let path = String(arg.dropFirst("--cmd-perf-trace=".count))
    FileManager.default.createFile(atPath: path, contents: nil)
    return FileHandle(forWritingAtPath: path)
  }()
  public static var enabled: Bool { handle != nil }
  public static var now: Double { ProcessInfo.processInfo.systemUptime * 1000 }
  public static func log(_ s: @autoclosure () -> String) {
    guard let handle else { return }
    handle.write((String(format: "%.1f ", now) + s() + "\n").data(using: .utf8)!)
  }
  public static func time<T>(_ label: String, _ body: () throws -> T) rethrows -> T {
    guard enabled else { return try body() }
    let t = now
    let r = try body()
    log(String(format: "%@ %.2fms", label, now - t))
    return r
  }
}
