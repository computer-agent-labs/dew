import AppKit

/// Test-only: the screen sampler's captures (`E2EScreenSampler`), taken by a second copy of the Dew binary started in
/// the mode `--e2e-capture-helper`.
///
/// Why: `CGWindowListCreateImage` of our own window, run on a thread of the app under test, takes SkyLight's connection
/// lock and waits there for the app's Core Animation transaction to synchronize; the main thread, committing that
/// transaction, waits for the same lock, and both sit until SkyLight's wait times out about 0.5 s later. That stalled 11
/// of 36 Workspaces sheet openings, and none with the sampler off. Another process has its own connection, so its
/// captures never hold a lock the app's commit needs.
///
/// The helper runs the sampler's own capture loop (`E2EScreenSampler.captureLoop`), two at once on the same window, and
/// sends each sample back over a pipe:
/// times, colours, cells and thumbnails as the loop made them, and a kept image's pixels with its layout and colour space,
/// so a sample reads the same as one taken in the app. macOS holds the app responsible for its child, so the helper's
/// captures use the app's Screen Recording grant; without one it says so at once (no prompt: it only asks
/// `CGPreflightScreenCaptureAccess`) and samplers capture in the app as before.
///
/// It captures only windows of the process that started it (the window's owner, which the window server tells without a
/// grant, must be its parent): Dew's Screen Recording grant, given for page screen sharing, never lets another program
/// that starts the binary in this mode capture someone else's window.
///
/// Its life: started on the first sampler of a run, one per app. It exits when its input closes (the app exited or
/// crashed, or the run ended) or the app's process ends, whichever it sees first; it never outlives the app.
///
/// What goes wrong with it (no grant, a refusal, the helper ending mid-sampler) is noted on stderr and in the log of the
/// test that saw it (`takeNotes`, from the runner).
///
/// `DEW_E2E_CAPTURE_HELPER=0` in the app's environment keeps every capture in the app.
enum E2ECaptureHelper {
  static let argument = "--e2e-capture-helper"

  /// The longest record the app reads: a kept image is one window's pixels, far below this.
  static let largestRecord: UInt64 = 1 << 29

  private static let notesLock = NSLock()
  nonisolated(unsafe) private static var notes: [String] = []

  /// What happened with the helper since the last call, for the running test's log.
  static func takeNotes() -> [String] {
    notesLock.withLock {
      defer { notes = [] }
      return notes
    }
  }

  fileprivate static func note(_ text: String) {
    FileHandle.standardError.write(Data("dew e2e: \(text)\n".utf8))
    notesLock.withLock { notes.append(text) }
  }

  /// Becomes the helper when the process was started as one; returns at once otherwise. First thing in `main.swift`,
  /// before anything else the app does at launch.
  static func runIfAsked(_ arguments: [String]) {
    guard arguments.count == 2, arguments[1] == argument else { return }
    Helper.run()
  }

  // MARK: The pipe's format

  /// Helper → app records: kind, payload length, payload (little-endian). App → helper: one text line per command,
  /// `start <id> <window> <x> <y> <width> <height> <keepsImages> <grid> <thumbnails>` and `stop <id>`.
  enum Kind: UInt32 {
    /// Payload: 1 byte, 1 when the helper can capture (it has the app's Screen Recording grant).
    case ready = 1
    case started = 2
    /// Payload: session id, then the sample (`encode`).
    case sample = 3
    /// The session's capture thread is done: no samples of it follow.
    case stopped = 4
    /// Payload: session id. Its window isn't the app's: nothing was captured.
    case refused = 5
  }

  struct Writer {
    var data = Data()
    mutating func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
    mutating func i32(_ v: Int32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
    mutating func f64(_ v: Double) { u64(v.bitPattern) }
    mutating func u64(_ v: UInt64) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
    mutating func bytes(_ b: [UInt8]) { u32(UInt32(b.count)); data.append(contentsOf: b) }
    mutating func blob(_ d: Data) { u64(UInt64(d.count)); data.append(d) }
  }

  struct Reader {
    let data: Data
    var at: Int
    init(_ data: Data) { self.data = data; at = data.startIndex }
    mutating func take(_ n: Int) throws -> Data {
      guard n >= 0, at + n <= data.endIndex else { throw CocoaError(.coderReadCorrupt) }
      defer { at += n }
      return data.subdata(in: at..<(at + n))
    }
    mutating func u32() throws -> UInt32 { UInt32(littleEndian: try take(4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }) }
    mutating func i32() throws -> Int32 { Int32(littleEndian: try take(4).withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }) }
    mutating func u64() throws -> UInt64 { UInt64(littleEndian: try take(8).withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }) }
    mutating func f64() throws -> Double { Double(bitPattern: try u64()) }
    mutating func bytes() throws -> [UInt8] { [UInt8](try take(Int(try u32()))) }
    mutating func blob() throws -> Data { try take(Int(try u64())) }
  }

  static func encode(_ s: E2EScreenSampler.Sample, into w: inout Writer) {
    w.f64(s.time); w.f64(s.r); w.f64(s.g); w.f64(s.b)
    w.bytes(s.cells)
    if let thumb = s.thumb { w.i32(Int32(thumb.count)); w.data.append(contentsOf: thumb) } else { w.i32(-1) }
    guard let image = s.image, let pixels = image.dataProvider?.data as Data? else { return w.u32(0) }
    w.u32(1)
    w.u32(UInt32(image.width)); w.u32(UInt32(image.height))
    w.u32(UInt32(image.bitsPerComponent)); w.u32(UInt32(image.bitsPerPixel)); w.u32(UInt32(image.bytesPerRow))
    w.u32(image.bitmapInfo.rawValue)
    w.blob(image.colorSpace?.copyICCData() as Data? ?? Data())
    w.blob(pixels)
  }

  static func decode(_ r: inout Reader) throws -> E2EScreenSampler.Sample {
    var s = E2EScreenSampler.Sample(time: try r.f64(), r: try r.f64(), g: try r.f64(), b: try r.f64())
    s.cells = try r.bytes()
    let thumbCount = try r.i32()
    if thumbCount >= 0 { s.thumb = [UInt8](try r.take(Int(thumbCount))) }
    guard try r.u32() == 1 else { return s }
    let width = Int(try r.u32()), height = Int(try r.u32())
    let bpc = Int(try r.u32()), bpp = Int(try r.u32()), bytesPerRow = Int(try r.u32())
    let info = CGBitmapInfo(rawValue: try r.u32())
    let icc = try r.blob(), pixels = try r.blob()
    let space = (icc.isEmpty ? nil : CGColorSpace(iccData: icc as CFData)) ?? CGColorSpace(name: CGColorSpace.sRGB)!
    if let provider = CGDataProvider(data: pixels as CFData) {
      s.image = CGImage(width: width, height: height, bitsPerComponent: bpc, bitsPerPixel: bpp, bytesPerRow: bytesPerRow, space: space,
                        bitmapInfo: info, provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
    return s
  }

  // MARK: The helper's side

  private enum Helper {
    private static let out = NSLock()
    private static let sessions = NSLock()
    nonisolated(unsafe) private static var stopped: Set<UInt32> = []
    nonisolated(unsafe) private static var parentWatch: DispatchSourceProcess?
    /// The app that started it: the only process whose windows it captures.
    nonisolated(unsafe) private static var parent: pid_t = 0

    static func run() -> Never {
      // The app ending: its end of the pipe closes (below, at EOF), and its process ends (here) — whichever comes first.
      parent = getppid()
      if parent <= 1 { exit(0) }
      let watch = DispatchSource.makeProcessSource(identifier: parent, eventMask: .exit, queue: .global())
      watch.setEventHandler { exit(0) }
      watch.resume()
      parentWatch = watch
      if getppid() != parent { exit(0) }
      signal(SIGPIPE, SIG_IGN)

      // The window server's connection, made while the grant is checked: a new process's first window list (the first
      // start's owner check) took 25–120 ms on the hosts. Made here, on a window that's no one's (nothing is listed),
      // the first sample came 45 ms sooner on a test Mac and about the same on a test Mac (2026-11-23).
      Thread.detachNewThread { _ = owner(of: 0) }
      var ready = Writer()
      ready.data.append(CGPreflightScreenCaptureAccess() ? 1 : 0)
      send(.ready, ready.data)
      while let line = readLine() {
        let parts = line.split(separator: " ")
        guard let command = parts.first, parts.count >= 2, let id = UInt32(parts[1]) else { continue }
        switch command {
        case "start" where parts.count == 10:
          guard let window = UInt32(parts[2]), let x = Double(parts[3]), let y = Double(parts[4]), let width = Double(parts[5]),
                let height = Double(parts[6]), let grid = Int(parts[8]) else { continue }
          start(id: id, window: window, region: CGRect(x: x, y: y, width: width, height: height),
                keepsImages: parts[7] == "1", grid: grid, thumbnails: parts[9] == "1")
        case "stop":
          sessions.withLock { _ = stopped.insert(id) }
        default:
          continue
        }
      }
      exit(0)
    }

    /// The process that owns `window`, as the window server says (no grant needed); nil when there's no such window.
    static func owner(of window: UInt32) -> pid_t? {
      let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(window)) as? [[String: Any]] ?? []
      let entry = info.first { ($0[kCGWindowNumber as String] as? Int) == Int(window) }
      return (entry?[kCGWindowOwnerPID as String] as? Int).map { pid_t($0) }
    }

    /// Capture loops per session. The window server answers another process about once a displayed frame per loop and
    /// lets about two captures a frame through in all (a third loop adds none): two keep captures less than a frame apart,
    /// as the scroll scores need (`WorkspaceOverviewSpeedSuite.seesEveryFrame`).
    static let loops = 2

    private static func start(id: UInt32, window: UInt32, region: CGRect, keepsImages: Bool, grid: Int, thumbnails: Bool) {
      var answer = Writer()
      answer.u32(id)
      guard owner(of: window) == parent else { return send(.refused, answer.data) }
      let kept = E2EScreenSampler.KeptFrames()
      let done = DispatchGroup()
      for _ in 0..<loops {
        done.enter()
        let thread = Thread {
          E2EScreenSampler.captureLoop(region: region, windowID: window, keepsImages: keepsImages, grid: grid, thumbnails: thumbnails,
                                       kept: kept, isStopped: { sessions.withLock { stopped.contains(id) } }) { sample in
            var w = Writer()
            w.u32(id)
            encode(sample, into: &w)
            send(.sample, w.data)
          }
          done.leave()
        }
        thread.qualityOfService = .userInteractive
        thread.start()
      }
      // Once both loops are done (each sends its samples before it returns): no sample of the session follows.
      done.notify(queue: .global(qos: .userInteractive)) {
        sessions.withLock { _ = stopped.remove(id) }
        var w = Writer()
        w.u32(id)
        send(.stopped, w.data)
      }
      send(.started, answer.data)
    }

    private static func send(_ kind: Kind, _ payload: Data) {
      var w = Writer()
      w.u32(kind.rawValue)
      w.u64(UInt64(payload.count))
      w.data.append(payload)
      out.withLock {
        w.data.withUnsafeBytes { raw in
          var offset = 0
          while offset < raw.count {
            let n = write(STDOUT_FILENO, raw.baseAddress! + offset, raw.count - offset)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { exit(0) }  // the app is gone
            offset += n
          }
        }
      }
    }
  }

  // MARK: The app's side

  /// The helper this app started, once it said it can capture; nil: capture in the app (the helper was turned off,
  /// couldn't start, has no grant, or has gone).
  static func client() -> Client? {
    let client = Client.shared
    return client.isUsable ? client : nil
  }

  final class Client: @unchecked Sendable {
    static let shared = Client()

    enum Start: Equatable {
      case started(UInt32)
      /// The window isn't the app's.
      case refused
      /// The helper didn't confirm it (it's gone, or didn't answer in time).
      case failed
    }

    private final class Session {
      let onSample: @Sendable (E2EScreenSampler.Sample) -> Void
      let started = DispatchSemaphore(value: 0)
      let stopped = DispatchSemaphore(value: 0)
      /// Under the client's lock.
      var refused = false
      /// Why the helper ended while this session ran (under the client's lock).
      var endedEarly: String?
      init(onSample: @escaping @Sendable (E2EScreenSampler.Sample) -> Void) { self.onSample = onSample }
    }

    private let lock = NSLock()
    private var sessions: [UInt32: Session] = [:]
    private var nextID: UInt32 = 1
    private var heardReady = false
    private var available = false
    private var gone = false
    private var input: FileHandle?
    private var pid: pid_t = 0

    var isUsable: Bool { lock.withLock { available && !gone } }

    private init() {
      if ProcessInfo.processInfo.environment["DEW_E2E_CAPTURE_HELPER"] == "0" { return }
      guard let executable = Bundle.main.executableURL?.path else { Self.unusable("has no executable path"); return }
      var toHelper: [Int32] = [0, 0], fromHelper: [Int32] = [0, 0]
      guard pipe(&toHelper) == 0 else { Self.unusable("got no pipe (errno \(errno))"); return }
      guard pipe(&fromHelper) == 0 else {
        close(toHelper[0]); close(toHelper[1])
        Self.unusable("got no pipe (errno \(errno))"); return
      }
      // None of the four ends reaches another process the app starts meanwhile (the engine's helpers, a task): the
      // helper's input would stay open after the app ends. The helper's own ends become its stdin and stdout below.
      for fd in toHelper + fromHelper { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
      // Only the two pipes and stderr reach the helper (POSIX_SPAWN_CLOEXEC_DEFAULT): never the profile lock's file
      // or the engine's descriptors.
      var attr: posix_spawnattr_t?
      posix_spawnattr_init(&attr)
      defer { posix_spawnattr_destroy(&attr) }
      posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT))
      var actions: posix_spawn_file_actions_t?
      posix_spawn_file_actions_init(&actions)
      defer { posix_spawn_file_actions_destroy(&actions) }
      posix_spawn_file_actions_adddup2(&actions, toHelper[0], STDIN_FILENO)
      posix_spawn_file_actions_adddup2(&actions, fromHelper[1], STDOUT_FILENO)
      posix_spawn_file_actions_addinherit_np(&actions, STDERR_FILENO)
      let argv: [UnsafeMutablePointer<CChar>?] = [strdup(executable), strdup(E2ECaptureHelper.argument), nil]
      defer { argv.forEach { free($0) } }
      let rc = posix_spawn(&pid, executable, &actions, &attr, argv, environ)
      close(toHelper[0])
      close(fromHelper[1])
      guard rc == 0 else {
        close(toHelper[1]); close(fromHelper[0])
        Self.unusable("couldn't start (posix_spawn \(rc))"); return
      }
      // A write after the helper has gone fails instead of ending the app with SIGPIPE.
      _ = fcntl(toHelper[1], F_SETNOSIGPIPE, 1)
      input = FileHandle(fileDescriptor: toHelper[1], closeOnDealloc: true)
      let ready = DispatchSemaphore(value: 0)
      let readFD = fromHelper[0]
      let thread = Thread { [self] in read(from: readFD, ready: ready) }
      thread.name = "E2E capture helper reader"
      thread.qualityOfService = .userInteractive
      thread.start()
      if ready.wait(timeout: .now() + 10) == .timedOut { finish("didn't answer in 10 s") }
      if !isUsable { lock.withLock { input = nil } }  // closes its input: it exits
    }

    private static func unusable(_ why: String) { E2ECaptureHelper.note("the capture helper \(why): samplers capture in the app") }

    /// Starts a session capturing `region` (window-server coordinates) of `windowID`. Anything but `.started`: the
    /// caller captures in the app. `onSample` runs on the helper's reader thread. `notesRefusal`: false for a refusal the
    /// caller asked for (the self-test), which then isn't noted in the test's log.
    func start(windowID: UInt32, region: CGRect, keepsImages: Bool, grid: Int, thumbnails: Bool, notesRefusal: Bool = true,
               onSample: @escaping @Sendable (E2EScreenSampler.Sample) -> Void) -> Start {
      let session = Session(onSample: onSample)
      let id: UInt32? = lock.withLock {
        guard available, !gone else { return nil }
        let id = nextID
        nextID += 1
        sessions[id] = session
        return id
      }
      guard let id else { return .failed }
      func drop() { lock.withLock { _ = sessions.removeValue(forKey: id) } }
      let line = "start \(id) \(windowID) \(region.minX) \(region.minY) \(region.width) \(region.height) "
        + "\(keepsImages ? 1 : 0) \(grid) \(thumbnails ? 1 : 0)\n"
      guard send(line) else { drop(); return .failed }
      let answered = session.started.wait(timeout: .now() + 5) == .success
      if lock.withLock({ session.refused }) {
        drop()
        if notesRefusal { E2ECaptureHelper.note("the capture helper refused window \(windowID): not this app's; that sampler captures in the app") }
        return .refused
      }
      guard answered else {
        _ = send("stop \(id)\n")  // its capture thread, if it starts late, ends at once
        drop()
        E2ECaptureHelper.note("the capture helper didn't confirm a sampler's start in 5 s: that sampler captures in the app")
        return .failed
      }
      guard isUsable else { drop(); return .failed }
      return .started(id)
    }

    /// Ends a session; once this returns every sample it took has been handed over. If the helper ended or didn't answer
    /// while it ran, its samples stop early: that goes in the test's log.
    func stop(_ id: UInt32) {
      guard let session = lock.withLock({ sessions[id] }) else { return }
      var problem: String?
      if send("stop \(id)\n"), session.stopped.wait(timeout: .now() + 10) == .timedOut {
        problem = "the capture helper didn't confirm a sampler's stop in 10 s"
      }
      lock.withLock {
        sessions.removeValue(forKey: id)
        if problem == nil { problem = session.endedEarly }
      }
      if let problem { E2ECaptureHelper.note("\(problem): that sampler's samples stop early") }
    }

    private func send(_ line: String) -> Bool {
      guard let input = lock.withLock({ gone ? nil : self.input }) else { return false }
      do { try input.write(contentsOf: Data(line.utf8)); return true } catch {
        finish("found its input closed (\(error.localizedDescription))")
        return false
      }
    }

    private func read(from fd: Int32, ready: DispatchSemaphore) {
      let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
      func exactly(_ n: Int) -> Data? {
        var data = Data()
        while data.count < n {
          guard let chunk = try? handle.read(upToCount: n - data.count), !chunk.isEmpty else { return nil }
          data.append(chunk)
        }
        return data
      }
      // Every way out of the loop ends here: waits end, the helper's input closes, and it's reaped.
      var why = "ended"
      records: while true {
        guard let header = exactly(12) else { break }
        var h = Reader(header)
        guard let raw = try? h.u32(), let length = try? h.u64() else { break }
        guard let kind = Kind(rawValue: raw) else { why = "sent a record of an unknown kind (\(raw))"; break }
        guard length <= E2ECaptureHelper.largestRecord else { why = "sent a record too long to read (\(length) bytes)"; break }
        guard let payload = exactly(Int(length)) else { break }
        var r = Reader(payload)
        switch kind {
        case .ready:
          let can = payload.first == 1
          lock.withLock { heardReady = true; available = can }
          if !can { E2ECaptureHelper.note("the capture helper has no Screen Recording grant: samplers capture in the app") }
          ready.signal()
        case .started, .refused, .stopped:
          guard let id = try? r.u32() else { why = "sent a record that didn't read"; break records }
          let session = lock.withLock {
            let session = sessions[id]
            if kind == .refused { session?.refused = true }
            return session
          }
          if kind == .stopped { session?.stopped.signal() } else { session?.started.signal() }
        case .sample:
          guard let id = try? r.u32(), let sample = try? E2ECaptureHelper.decode(&r) else {
            why = "sent a sample that didn't read"
            break records
          }
          lock.withLock { sessions[id] }?.onSample(sample)
        }
      }
      finish(why)
      ready.signal()
      waitpid(pid, nil, 0)  // reaped: no zombie for the rest of the run
    }

    /// The helper is no use from here on: every wait for it ends, and later samplers capture in the app.
    private func finish(_ why: String) {
      let ended: (sessions: [Session], noted: Bool)? = lock.withLock {
        guard !gone else { return nil }
        gone = true
        input = nil  // closes its input: a helper still running exits
        let running = Array(sessions.values)
        for session in running { session.endedEarly = "the capture helper \(why)" }
        // Noted where it mattered: it was capturing, or the app was waiting for it to say whether it can.
        return (running, available || !heardReady)
      }
      guard let ended else { return }
      if ended.noted { E2ECaptureHelper.note("the capture helper \(why): samplers capture in the app from here on") }
      for session in ended.sessions { session.started.signal(); session.stopped.signal() }
    }
  }
}
