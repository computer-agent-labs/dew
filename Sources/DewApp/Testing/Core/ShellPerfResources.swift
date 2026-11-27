#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import Darwin

/// What the whole app costs the Mac over a stretch of time (`UIShellPerfTests`): CPU time, CPU energy and footprint of
/// every process of ours (`proc_pid_rusage` v6, keyed by pid + start time so a recycled pid isn't mixed up), WindowServer's
/// CPU (`top`, the only reader that works without root) and the GPU's utilisation (`ioreg`, device-wide: other apps count
/// too). Sampled only at a window's ends (and the GPU every 2 s off the main thread): nothing runs inside a timed action.
enum ShellPerfResources {
  struct Key: Hashable, Sendable { var pid: pid_t; var start: UInt64 }

  struct Proc: Sendable {
    var cls: String
    var cpuNs: UInt64
    var energyNJ: UInt64
    var footprint: UInt64
    var resident: UInt64
    var wakeups: UInt64
  }

  struct Tree: Sendable {
    var time: Double
    /// `mach_absolute_time` when sampled (the unit of `ri_proc_start_abstime`).
    var abs: UInt64
    var procs: [Key: Proc]
  }

  /// Per class (main, gpu, renderer, utility, other): CPU ms, CPU energy (mJ; nil = the counter reads 0 everywhere,
  /// unsupported), wakeups and how many processes; plus processes that came or went inside the window.
  struct Delta: Sendable {
    var seconds: Double
    var cpuMs: [String: Double] = [:]
    var energyMJ: [String: Double] = [:]
    var wakeups: [String: Double] = [:]
    var count: [String: Int] = [:]
    var born = 0
    var exited = 0
    var energyAvailable = false
    /// Totals leave out the suite's own sampling tools (`sampler`).
    var totalCPUms: Double { cpuMs.filter { $0.key != "sampler" }.values.reduce(0, +) }
    var totalEnergyMJ: Double? { energyAvailable ? energyMJ.filter { $0.key != "sampler" }.values.reduce(0, +) : nil }
  }

  private static let timebase: mach_timebase_info_data_t = {
    var tb = mach_timebase_info_data_t()
    mach_timebase_info(&tb)
    return tb
  }()

  /// Mach ticks (the unit of `ri_user_time` / `ri_system_time` on Apple silicon) to ns.
  static func ns(fromTicks ticks: UInt64) -> UInt64 { ticks * UInt64(timebase.numer) / UInt64(max(1, timebase.denom)) }

  static func usage(_ pid: pid_t) -> rusage_info_v6? {
    var info = rusage_info_v6()
    let rc = withUnsafeMutablePointer(to: &info) { ptr in
      ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
    }
    return rc == 0 ? info : nil
  }

  /// The tools this suite runs as the app's children to sample (`top`, `ioreg`, `pgrep`): not the app's cost.
  static let samplerNames: Set<String> = ["top", "ioreg", "pgrep"]

  static func cls(_ pid: pid_t, root: pid_t) -> String {
    if pid == root { return "main" }
    if samplerNames.contains(E2EProcess.name(of: pid)) { return "sampler" }
    let args = E2EProcess.arguments(of: pid)
    let type = args.first { $0.hasPrefix("--type=") }.map { String($0.dropFirst(7)) } ?? ""
    switch type {
    case "gpu-process": return "gpu"
    case "renderer": return "renderer"
    case "utility": return "utility"
    default: return "other"
    }
  }

  /// Every process of ours now.
  static func tree(root: pid_t = getpid()) -> Tree {
    let abs = mach_absolute_time()
    var procs: [Key: Proc] = [:]
    var queue = [root]
    var seen = Set<pid_t>()
    while let p = queue.popLast() {
      guard seen.insert(p).inserted else { continue }
      queue.append(contentsOf: E2EProcess.children(of: p))
      guard let u = usage(p) else { continue }
      procs[Key(pid: p, start: u.ri_proc_start_abstime)] = Proc(
        cls: cls(p, root: root), cpuNs: ns(fromTicks: u.ri_user_time + u.ri_system_time), energyNJ: u.ri_energy_nj,
        footprint: u.ri_phys_footprint, resident: u.ri_resident_size, wakeups: u.ri_pkg_idle_wkups + u.ri_interrupt_wkups)
    }
    return Tree(time: ProcessInfo.processInfo.systemUptime, abs: abs, procs: procs)
  }

  /// `b − a`. A process that started inside the window counts from zero; one that exited inside it loses its tail (counted
  /// in `exited`: a run with exits is less exact, not invalid).
  static func delta(_ a: Tree, _ b: Tree) -> Delta {
    var d = Delta(seconds: b.time - a.time)
    for (key, p) in b.procs {
      let before = a.procs[key]
      if before == nil {
        guard key.start >= a.abs else { continue }   // existed before but wasn't readable then: no baseline
        d.born += 1
      }
      let cpu = Double(p.cpuNs &- (before?.cpuNs ?? 0)) / 1e6
      let energy = Double(p.energyNJ &- (before?.energyNJ ?? 0)) / 1e6
      d.cpuMs[p.cls, default: 0] += max(0, cpu)
      d.energyMJ[p.cls, default: 0] += max(0, energy)
      d.wakeups[p.cls, default: 0] += Double(p.wakeups &- (before?.wakeups ?? 0))
      d.count[p.cls, default: 0] += 1
      if p.energyNJ > 0 { d.energyAvailable = true }
    }
    d.exited = a.procs.keys.filter { b.procs[$0] == nil }.count
    return d
  }

  /// Records `d` as metrics `<prefix>.cpu_ms.<cls>`, `<prefix>.energy_mj.<cls>` (if supported), totals, per-second rates.
  @MainActor static func record(_ d: Delta, into ctx: E2EContext, prefix: String, perAction: Int? = nil) {
    let n = Double(max(1, perAction ?? 1))
    let suffix = perAction == nil ? "" : "_per_pair"
    for (cls, ms) in d.cpuMs.sorted(by: { $0.key < $1.key }) { ctx.metric("\(prefix).cpu_ms\(suffix).\(cls)", ms / n) }
    ctx.metric("\(prefix).cpu_ms\(suffix).total", d.totalCPUms / n)
    if d.energyAvailable {
      for (cls, mj) in d.energyMJ.sorted(by: { $0.key < $1.key }) { ctx.metric("\(prefix).energy_mj\(suffix).\(cls)", mj / n, unit: "mJ") }
      ctx.metric("\(prefix).energy_mj\(suffix).total", (d.totalEnergyMJ ?? 0) / n, unit: "mJ")
      ctx.metric("\(prefix).power_mw.total", (d.totalEnergyMJ ?? 0) / max(0.001, d.seconds), unit: "mW")
    } else {
      ctx.log("\(prefix): CPU energy counter unsupported (reads 0): N/A")
    }
    ctx.metric("\(prefix).cpu_pct.total", d.totalCPUms / max(1, d.seconds * 10), unit: "%")
    ctx.metric("\(prefix).wakeups_per_s.main", (d.wakeups["main"] ?? 0) / max(0.001, d.seconds), unit: "count")
    ctx.log(String(format: "%@: %.1f s, CPU %.0f ms (main %.0f, gpu %.0f, renderer %.0f, other %.0f), energy %@, born %d exited %d",
                   prefix, d.seconds, d.totalCPUms, d.cpuMs["main"] ?? 0, d.cpuMs["gpu"] ?? 0, d.cpuMs["renderer"] ?? 0,
                   (d.cpuMs["utility"] ?? 0) + (d.cpuMs["other"] ?? 0),
                   d.totalEnergyMJ.map { String(format: "%.0f mJ", $0) } ?? "N/A", d.born, d.exited))
  }

  // MARK: WindowServer

  /// WindowServer's pid (`pgrep`: `proc_name` can't read a root process's name).
  static func windowServerPID() -> pid_t? {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
    p.arguments = ["-x", "WindowServer"]
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return nil }
    let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    p.waitUntilExit()
    return text.split(separator: "\n").first.flatMap { pid_t($0.trimmingCharacters(in: .whitespaces)) }
  }

  /// WindowServer's average CPU % over the next `seconds` (`top -l 2 -s N`: the second sample is the delta), nil if it
  /// can't be read. Start it as the window starts; await it as the window ends.
  static func windowServerCPU(seconds: Int) -> Task<Double?, Never> {
    Task.detached {
      guard let ws = windowServerPID() else { return nil }
      let p = Process()
      p.executableURL = URL(fileURLWithPath: "/usr/bin/top")
      p.arguments = ["-l", "2", "-s", String(max(1, seconds)), "-pid", String(ws), "-stats", "pid,cpu"]
      let pipe = Pipe()
      p.standardOutput = pipe
      p.standardError = FileHandle.nullDevice
      do { try p.run() } catch { return nil }
      let data = pipe.fileHandleForReading.readDataToEndOfFile()
      p.waitUntilExit()
      let lines = String(decoding: data, as: UTF8.self).split(separator: "\n")
      // The last line for its pid is the second (delta) sample.
      let value = lines.last { $0.trimmingCharacters(in: .whitespaces).hasPrefix("\(ws) ") }?
        .split(separator: " ", omittingEmptySubsequences: true).dropFirst().first.flatMap { Double($0) }
      return value
    }
  }

  // MARK: GPU

  /// Samples the GPU's device utilisation every 2 s until cancelled; returns the samples (%).
  static func gpuSampler() -> Task<[Double], Never> {
    Task.detached {
      var samples: [Double] = []
      while !Task.isCancelled {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/ioreg")
        p.arguments = ["-r", "-d", "1", "-w", "0", "-c", "IOAccelerator"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        if (try? p.run()) != nil {
          let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
          p.waitUntilExit()
          if let r = text.range(of: "\"Device Utilization %\"=") {
            let digits = text[r.upperBound...].prefix { $0.isNumber }
            if let v = Double(digits) { samples.append(v) }
          }
        }
        try? await Task.sleep(nanoseconds: 2_000_000_000)
      }
      return samples
    }
  }

  // MARK: The whole Mac

  /// Every core's CPU ticks so far (`HOST_CPU_LOAD_INFO`): busy (user + system + nice) and idle.
  struct CPUTicks: Sendable { var busy: UInt64; var idle: UInt64 }

  private static let host = mach_host_self()

  static func cpuTicks() -> CPUTicks? {
    var info = host_cpu_load_info()
    var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count) }
    }
    guard kr == KERN_SUCCESS else { return nil }
    let t = info.cpu_ticks   // user, system, idle, nice
    return CPUTicks(busy: UInt64(t.0) + UInt64(t.1) + UInt64(t.3), idle: UInt64(t.2))
  }

  /// The share of all cores' time that was idle between `a` and `b` (1 = the Mac did nothing; the app's own work counts
  /// as busy). The gate for a fair trial on a Mac other threads share: the 1-minute load average lags by minutes.
  static func idleFraction(_ a: CPUTicks?, _ b: CPUTicks?) -> Double? {
    guard let a, let b else { return nil }
    let busy = Double(b.busy &- a.busy), idle = Double(b.idle &- a.idle)
    return busy + idle > 0 ? idle / (busy + idle) : nil
  }

  // MARK: Main thread

  /// The calling thread's CPU time (ms), nil if Mach won't say (never 0 for "unknown").
  static func threadCPUms() -> Double? {
    var info = thread_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info_data_t>.size / MemoryLayout<natural_t>.size)
    let port = mach_thread_self()
    defer { mach_port_deallocate(mach_task_self_, port) }
    let kr = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { thread_info(port, thread_flavor_t(THREAD_BASIC_INFO), $0, &count) }
    }
    guard kr == KERN_SUCCESS else { return nil }
    return Double(info.user_time.seconds + info.system_time.seconds) * 1000
      + Double(info.user_time.microseconds + info.system_time.microseconds) / 1000
  }
}
