#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import Darwin
import Foundation

/// Where the main thread's time goes, without a debugger (`UIShellPerfTests` profile spec): a background thread stops the
/// main thread every `interval`, reads its registers, walks its frame-pointer chain (inside the main thread's stack only,
/// so no read can fault) and lets it go. Each sample counts its top frame ("self") and every return address once
/// ("inclusive"). Afterwards system frames are named with `dladdr`; frames in Dew's own images keep their offset in the
/// image so `atos` can name them from the dSYM. A diagnostic: the stops slow the main thread a little, so never mix it
/// with timed runs. On Intel the walk starts at the instruction pointer alone: there is no link register, and the word
/// at the stack pointer is a return address only in a function that hasn't set up its frame yet.
final class MainThreadSampler: @unchecked Sendable {
  private let main: thread_act_t
  private let stackLow: UInt
  private let stackHigh: UInt
  private let interval: useconds_t
  private let lock = NSLock()
  private var running = false
  private var thread: Thread?
  private(set) var samples = 0
  private var selfCounts: [UInt: Int] = [:]
  private var inclusiveCounts: [UInt: Int] = [:]
  /// Whole stacks (leaf first), counted: who called what (the per-address counts can't say).
  private var stacks: [[UInt]: Int] = [:]
  private static let maxStacks = 20_000

  /// Call on the main thread.
  @MainActor init(intervalMicroseconds: useconds_t = 1000) {
    main = mach_thread_self()
    let pthread = pthread_self()
    let high = UInt(bitPattern: pthread_get_stackaddr_np(pthread))
    stackHigh = high
    stackLow = high - UInt(pthread_get_stacksize_np(pthread))
    interval = intervalMicroseconds
  }

  deinit { mach_port_deallocate(mach_task_self_, main) }

  func start() {
    lock.lock(); running = true; lock.unlock()
    let t = Thread { [weak self] in
      while let self, self.isRunning { self.sampleOnce(); usleep(self.interval) }
    }
    t.qualityOfService = .userInteractive
    t.start()
    thread = t
  }

  func stop() {
    lock.lock(); running = false; lock.unlock()
    usleep(interval * 3)
  }

  private var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return running }

  /// Strips pointer-authentication bits from a return address (arm64e system code signs them; on Intel, a no-op).
  private static func strip(_ p: UInt) -> UInt { p & 0x0000_7FFF_FFFF_FFFF }

  private func sampleOnce() {
    var frames = [UInt]()
    frames.reserveCapacity(96)
    guard thread_suspend(main) == KERN_SUCCESS else { return }
    // The top frames and the first frame pointer. Both chips lay a frame out the same way: the caller's frame pointer,
    // then the return address.
    #if arch(arm64)
    var state = arm_thread_state64_t()
    var count = mach_msg_type_number_t(MemoryLayout<arm_thread_state64_t>.size / MemoryLayout<UInt32>.size)
    let kr = withUnsafeMutablePointer(to: &state) {
      $0.withMemoryRebound(to: natural_t.self, capacity: Int(count)) { thread_get_state(main, ARM_THREAD_STATE64, $0, &count) }
    }
    let top = [Self.strip(UInt(state.__pc)), Self.strip(UInt(state.__lr))], framePointer = UInt(state.__fp)
    #else
    var state = x86_thread_state64_t()
    var count = mach_msg_type_number_t(MemoryLayout<x86_thread_state64_t>.size / MemoryLayout<UInt32>.size)
    let kr = withUnsafeMutablePointer(to: &state) {
      $0.withMemoryRebound(to: natural_t.self, capacity: Int(count)) { thread_get_state(main, x86_THREAD_STATE64, $0, &count) }
    }
    let top = [UInt(state.__rip)], framePointer = UInt(state.__rbp)
    #endif
    if kr == KERN_SUCCESS {
      frames += top
      var fp = framePointer
      while frames.count < 96, fp >= stackLow, fp + 16 <= stackHigh, fp & 7 == 0 {
        let pair = UnsafePointer<UInt>(bitPattern: fp)!
        let next = pair[0], ret = Self.strip(pair[1])
        if ret == 0 { break }
        frames.append(ret)
        if next <= fp { break }
        fp = next
      }
    }
    thread_resume(main)
    guard let top = frames.first else { return }
    lock.lock()
    samples += 1
    selfCounts[top, default: 0] += 1
    for f in Set(frames) { inclusiveCounts[f, default: 0] += 1 }
    if stacks[frames] != nil || stacks.count < Self.maxStacks { stacks[frames, default: 0] += 1 }
    lock.unlock()
  }

  /// Samples whose stack has a frame in a system image named with `symbol` in it (`dladdr`; Dew's own images have no
  /// names here). Call after `stop()`.
  func samples(withFrameNamed symbol: String) -> Int {
    lock.lock(); let allStacks = stacks; lock.unlock()
    var named: [UInt: Bool] = [:]
    func matches(_ addr: UInt) -> Bool {
      if let known = named[addr] { return known }
      var info = Dl_info()
      let hit = dladdr(UnsafeRawPointer(bitPattern: addr), &info) != 0
        && info.dli_sname.map { String(cString: $0).contains(symbol) } == true
      named[addr] = hit
      return hit
    }
    return allStacks.reduce(0) { sum, entry in sum + (entry.key.contains(where: matches) ? entry.value : 0) }
  }

  /// The counts as JSON: `samples`, and per address its count, the image and either the symbol (`dladdr`) or, for Dew's
  /// own images, the image's load address so `atos -l <load> -o <dSYM>` names it.
  func report() -> Data {
    lock.lock(); let selfC = selfCounts, incl = inclusiveCounts, n = samples, allStacks = stacks; lock.unlock()
    var entries: [[String: Any]] = []
    var addresses = Set(selfC.keys).union(incl.keys)
    let topStacks = allStacks.sorted { $0.value > $1.value }.prefix(400)
    for (stack, _) in topStacks { addresses.formUnion(stack) }
    for addr in addresses {
      var info = Dl_info()
      var entry: [String: Any] = ["addr": String(addr, radix: 16), "self": selfC[addr] ?? 0, "incl": incl[addr] ?? 0]
      if dladdr(UnsafeRawPointer(bitPattern: addr), &info) != 0 {
        let image = info.dli_fname.map { String(cString: $0) } ?? "?"
        entry["image"] = (image as NSString).lastPathComponent
        entry["load"] = String(UInt(bitPattern: info.dli_fbase), radix: 16)
        let own = image.contains("/Dew.app/") && !image.contains("Chromium Embedded Framework")
        // Dew's own frames keep their offset for `atos`; a Debug build's exported names come too (mangled).
        if let name = info.dli_sname, !own || image.hasSuffix(".debug.dylib") { entry["symbol"] = String(cString: name) }
      }
      entries.append(entry)
    }
    let stackList: [[String: Any]] = topStacks.map { ["count": $0.value, "frames": $0.key.map { String($0, radix: 16) }] }
    let json: [String: Any] = ["samples": n, "frames": entries, "stacks": stackList]
    return (try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])) ?? Data()
  }
}
