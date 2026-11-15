import Darwin
import Foundation
import os

/// Marks on the way from process start to the first window, the same points in today's app and the AppKit twin, so a
/// launch's timeline lines up side by side (untraced and traced launches).
///
/// Each mark is an `os_signpost` event (subsystem `com.dewbrowser.macos`, category `launch`) for Instruments, and with
/// `DEW_LAUNCH_MARKS=1` in the environment also a line on stderr: `dew launch: <mark> <ms since process start> ms`.
/// Each mark is taken once per process.
enum LaunchMarks {
  private static let signposter = OSSignposter(subsystem: "com.dewbrowser.macos", category: "launch")
  private static let logs = ProcessInfo.processInfo.environment["DEW_LAUNCH_MARKS"] == "1"
  nonisolated(unsafe) private static var taken = Set<String>()
  private static let lock = NSLock()

  /// The process's start (the kernel's), in the wall clock.
  private static let processStart: Date = {
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
    guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return Date() }
    let start = info.kp_proc.p_un.__p_starttime
    return Date(timeIntervalSince1970: Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000)
  }()

  /// Milliseconds since the process started.
  static var sinceStart: Double { Date().timeIntervalSince(processStart) * 1000 }

  static func mark(_ name: StaticString) {
    let key = "\(name)"
    lock.lock()
    let first = taken.insert(key).inserted
    lock.unlock()
    guard first else { return }
    signposter.emitEvent(name)
    if logs { FileHandle.standardError.write("dew launch: \(key) \(String(format: "%.1f", sinceStart)) ms\n".data(using: .utf8)!) }
  }

  /// Whether marks print (`DEW_LAUNCH_MARKS=1`): a caller can time finer steps then.
  static var printing: Bool { logs }

  /// A step's own length (only while printing): `dew launch: <name> took <ms> ms`.
  static func took(_ name: String, ms: Double) {
    guard logs else { return }
    FileHandle.standardError.write("dew launch: \(name) took \(String(format: "%.1f", ms)) ms\n".data(using: .utf8)!)
  }

  /// `mark` for a caller on the main thread that runs again and again after launch (a sidebar cell's configure): after
  /// its first call it costs one Bool, not a lock and a string.
  @MainActor static func markOnce(_ name: StaticString, _ done: inout Bool) {
    guard !done else { return }
    done = true
    mark(name)
  }

  @MainActor private static var rootDone = false

  /// The root view's first layout, and the end of that run-loop turn (its frame committed on the way to the screen).
  /// Called from every root layout (today's `RootHostingView`, the twin's `TwinRootView`): after the first, one Bool.
  @MainActor static func rootLaidOut() {
    guard !rootDone else { return }
    rootDone = true
    // The twin printed its launch tally just before; today's app only stops it.
    TwinLaunchTally.stop()
    mark("root.firstLayout")
    DispatchQueue.main.async { LaunchMarks.mark("root.firstTurnDone") }
  }
}
