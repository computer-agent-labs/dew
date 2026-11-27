#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import Darwin
import DewCore

// A process tree's CPU share between two snapshots, shared with suites the AppKit twin compiles (docs/app-ui.md),
// apart from RealWorldSuite.swift, which waits in the twin.

extension E2EProcess {
  /// CPU % (of one core) between two snapshots: total, per process class, and the five busiest processes.
  static func cpuPercent(from a: Snapshot, to b: Snapshot, wallNs: UInt64, mainPID: Int32 = getpid())
    -> (total: Double, byClass: [String: Double], top: [(pid: Int32, type: String, percent: Double)]) {
    let before = Dictionary(a.processes.map { ($0.pid, $0.cpuNs) }, uniquingKeysWith: { x, _ in x })
    var byClass: [String: Double] = [:], per: [(pid: Int32, type: String, percent: Double)] = []
    for p in b.processes {
      let delta = Double(p.cpuNs &- (before[p.pid] ?? 0)) / Double(max(1, wallNs)) * 100   // new processes: all their CPU
      let cls = p.pid == mainPID ? "main" : (p.type == "gpu-process" ? "gpu" : (p.type == "renderer" || p.type == "utility" ? p.type : "other"))
      byClass[cls, default: 0] += delta
      per.append((p.pid, p.type, delta))
    }
    return (byClass.values.reduce(0, +), byClass, Array(per.sorted { $0.percent > $1.percent }.prefix(5)))
  }
}
