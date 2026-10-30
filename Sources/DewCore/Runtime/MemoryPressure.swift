import Darwin
import Foundation

/// The app's processes: the browser process and Chromium's helpers under it (renderers, GPU, utilities), each with its
/// physical footprint (the figure Activity Monitor shows as Memory; shared pages aren't counted twice the way RSS does).
public struct ProcessCensus: Sendable {
  public struct Process: Sendable {
    public var pid: Int32
    /// Chromium's `--type=` (renderer, gpu-process, utility…); "" for the browser process.
    public var type: String
    public var footprintBytes: UInt64
    public init(pid: Int32, type: String, footprintBytes: UInt64) {
      self.pid = pid; self.type = type; self.footprintBytes = footprintBytes
    }
  }

  public var processes: [Process]
  public init(processes: [Process]) { self.processes = processes }

  public var footprintBytes: UInt64 { processes.reduce(0) { $0 + $1.footprintBytes } }
  /// Renderer processes by pid.
  public var renderers: [Int32: UInt64] {
    Dictionary(processes.filter { $0.type == "renderer" }.map { ($0.pid, $0.footprintBytes) }, uniquingKeysWith: { a, _ in a })
  }

  /// This process and everything under it, now (a few ms for ~100 processes; call it off the main thread).
  public static func current(root: pid_t = getpid()) -> ProcessCensus {
    var out: [Process] = []
    var queue = [root]
    var seen = Set<pid_t>()
    while let pid = queue.popLast() {
      guard seen.insert(pid).inserted else { continue }
      var info = rusage_info_v4()
      let rc = withUnsafeMutablePointer(to: &info) { ptr in
        ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
      }
      if rc == 0 {
        let type = pid == root ? "" : (arguments(of: pid).first { $0.hasPrefix("--type=") }.map { String($0.dropFirst(7)) } ?? "")
        out.append(Process(pid: pid, type: type, footprintBytes: info.ri_phys_footprint))
      }
      queue.append(contentsOf: children(of: pid))
    }
    return ProcessCensus(processes: out)
  }

  static func children(of pid: pid_t) -> [pid_t] {
    let n = proc_listchildpids(pid, nil, 0)
    guard n > 0 else { return [] }
    var pids = [pid_t](repeating: 0, count: Int(n) * 2 + 16)
    let got = proc_listchildpids(pid, &pids, Int32(pids.count * MemoryLayout<pid_t>.size))
    return Array(pids.prefix(Int(max(0, got)))).filter { $0 > 0 }
  }

  /// argv of a process of this user (sysctl KERN_PROCARGS2).
  public static func arguments(of pid: pid_t) -> [String] {
    var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
    var size = 0
    guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return [] }
    var buf = [UInt8](repeating: 0, count: size)
    guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [] }
    let argc = buf.withUnsafeBytes { $0.load(as: Int32.self) }
    var i = MemoryLayout<Int32>.size
    while i < size && buf[i] != 0 { i += 1 }        // executable path
    while i < size && buf[i] == 0 { i += 1 }        // padding
    var out: [String] = []
    while out.count < Int(argc) && i < size {
      let start = i
      while i < size && buf[i] != 0 { i += 1 }
      out.append(String(decoding: buf[start..<i], as: UTF8.self))
      i += 1
    }
    return out
  }
}

/// Memory pressure (proposal B, 2026-10-27): when the Mac runs short of memory, or the app's processes
/// pass a budget, hidden pages are freed — first those whose own renderer processes hold the most memory (a page
/// full of iframes from other sites has a renderer for each), so freeing one takes its whole process tree away. A page
/// keeps its browser for what the user sees, hears or typed (`SuspensionPolicy.pressureKeepReason`), and one hidden
/// for less than `minimumHidden` stays unless the Mac's pressure is critical. It reloads at its URL when opened again.
public enum PressureRelief {
  public enum Level: String, Sendable {
    /// The app's processes are over `budgetBytes`: free down to `targetBytes`.
    case budget
    /// macOS says memory is getting short: free down to the target, and at least `warningMinimumBytes`.
    case warning
    /// macOS says memory is critically short: free every page that may be.
    case critical
  }

  /// A hidden page that may be freed, with what its renderers hold.
  public struct Page: Sendable, Equatable {
    public var id: UUID
    /// Footprint of the renderer processes only this page uses (they exit with it).
    public var reclaimableBytes: UInt64
    /// How many renderer processes only this page uses.
    public var ownRenderers: Int
    public var lastAccessed: Date?
    public init(id: UUID, reclaimableBytes: UInt64, ownRenderers: Int, lastAccessed: Date?) {
      self.id = id; self.reclaimableBytes = reclaimableBytes; self.ownRenderers = ownRenderers; self.lastAccessed = lastAccessed
    }
  }

  /// A third of the Mac's memory (8 GB on 24 GB, 5.3 GB on 16 GB; 2026-10-27).
  public static var budgetBytes: UInt64 { ProcessInfo.processInfo.physicalMemory / 3 }
  /// Passes free down to 85 % of the budget, so the next sample doesn't start another pass at once.
  public static func targetBytes(budget: UInt64) -> UInt64 { budget / 100 * 85 }
  public static let warningMinimumBytes: UInt64 = 512 << 20
  public static let minimumHidden: TimeInterval = 60

  /// The pages to free, in order: the most memory their own renderers hold first, then the least recently used.
  /// `excessBytes` nil frees them all; otherwise pages are taken until their renderers add up to it (a page none of whose
  /// renderers is its own alone still counts for nothing and comes last).
  public static func pagesToFree(_ pages: [Page], excessBytes: UInt64?) -> [UUID] {
    let ranked = pages.sorted {
      if $0.reclaimableBytes != $1.reclaimableBytes { return $0.reclaimableBytes > $1.reclaimableBytes }
      return ($0.lastAccessed ?? .distantPast) < ($1.lastAccessed ?? .distantPast)
    }
    guard let excess = excessBytes else { return ranked.map(\.id) }
    var freed: UInt64 = 0
    var out: [UUID] = []
    for page in ranked where freed < excess {
      out.append(page.id)
      freed += page.reclaimableBytes
    }
    return out
  }

  /// How much a pass at `level` should free from `footprint` (nil: all it may).
  public static func excess(at level: Level, footprint: UInt64, budget: UInt64) -> UInt64? {
    let target = targetBytes(budget: budget)
    let over = footprint > target ? footprint - target : 0
    switch level {
    case .budget: return footprint > budget ? over : 0
    case .warning: return max(over, warningMinimumBytes)
    case .critical: return nil
    }
  }

  /// What a pass did (counts and sizes only).
  public struct Result: Sendable, Equatable {
    public var level: Level
    public var freed: [UUID] = []
    public var estimatedBytes: UInt64 = 0
    public var renderers = 0
    public var candidates = 0
    public init(level: Level) { self.level = level }
  }
}
