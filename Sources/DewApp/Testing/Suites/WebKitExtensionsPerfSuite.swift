#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import Darwin
import DewCore
import DewEngine

/// Footprint, CPU time and wakeups of the app, its Chromium helpers (its child processes) and WebKit's processes it's
/// responsible for (XPC services, not its children), by class.
enum PerfProcesses {
  struct Usage {
    var footprintMB = 0.0
    var cpuNs: UInt64 = 0
    var wakeups: UInt64 = 0
    var count = 0
  }

  private typealias Responsible = @convention(c) (pid_t) -> pid_t
  private static let responsible: Responsible? = {
    guard let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
    return unsafeBitCast(f, to: Responsible.self)
  }()

  static func usage() -> [String: Usage] {
    let me = getpid()
    var classes: [Int32: String] = [:]
    for p in E2EProcess.snapshot().processes {
      classes[p.pid] = p.pid == me ? "main" : p.type == "gpu-process" ? "gpu" : p.type == "renderer" ? "renderer"
        : p.type == "utility" ? "utility" : "other"
    }
    let n = proc_listallpids(nil, 0)
    var pids = [pid_t](repeating: 0, count: Int(max(n, 0)) + 64)
    let got = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
    for pid in pids.prefix(Int(max(got, 0))) where pid > 0 && classes[pid] == nil {
      var name = [CChar](repeating: 0, count: 256)
      proc_name(pid, &name, UInt32(name.count))
      let n = cString(name)
      guard n.hasPrefix("com.apple.WebKit."), responsible?(pid) == me else { continue }
      classes[pid] = n.contains("WebContent") ? "webkit_content" : n.contains("Networking") ? "webkit_network"
        : n.contains("GPU") ? "webkit_gpu" : "webkit_other"
    }
    var out: [String: Usage] = [:]
    // rusage's CPU times are mach ticks (125/3 ns each on Apple silicon, 1 on Intel), not nanoseconds.
    var timebase = mach_timebase_info_data_t()
    mach_timebase_info(&timebase)
    for (pid, cls) in classes {
      var info = rusage_info_v4()
      let ok = withUnsafeMutablePointer(to: &info) { ptr in
        ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
      }
      guard ok == 0 else { continue }
      var u = out[cls] ?? Usage()
      u.footprintMB += Double(info.ri_phys_footprint) / 1_048_576
      u.cpuNs &+= (info.ri_user_time &+ info.ri_system_time) &* UInt64(timebase.numer) / UInt64(max(1, timebase.denom))
      u.wakeups &+= info.ri_pkg_idle_wkups &+ info.ri_interrupt_wkups
      u.count += 1
      out[cls] = u
    }
    return out
  }
}
