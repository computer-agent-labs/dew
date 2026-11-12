import Charts
import DewCore
import SwiftUI

/// What a problem report can carry from the Mac besides Dew's crash report, gathered when the sheet opens: each part
/// is a row with its own tick, and what's ticked is sent, redacted
/// as the person sees it. Defaults: health, recent problems and the log on; crash dumps and
/// macOS's reports off. Every send asks again.
@Observable @MainActor
final class ReportBundle {
  static let window = FlightRecorder.reportWindow
  static let dumpWindow: TimeInterval = 24 * 60 * 60
  static let payloadWindow: TimeInterval = 7 * 24 * 60 * 60
  static let logLimit = 1 * 1024 * 1024
  static let dumpsAtMost = 3
  static let payloadsAtMost = 5

  var samples: [HealthSample] = []
  var events: [JournalEvent] = []
  /// nil while it's being read.
  var log: String?
  var dumps: [(url: URL, bytes: Int)] = []
  var payloads: [(url: URL, bytes: Int)] = []
  var slow: [DewReportAttachment] = []
  var capturingSlow = false
  /// "Dew is slow right now" was asked for and macOS gave no samples (it can refuse to let one process read another).
  var slowFailed = false
  /// The files as they'd be sent, built once when what they're made of arrives (never on a redraw): each keystroke in
  /// the sheet reads only their sizes. Crash dumps are read only at Send and See everything.
  private(set) var healthFile: DewReportAttachment?
  private(set) var journalFile: DewReportAttachment?
  private(set) var logFile: DewReportAttachment?
  private(set) var payloadFiles: [DewReportAttachment] = []
  /// Dew's crash report as a file, built once when the sheet finds it (`setCrash`).
  private(set) var crashFile: DewReportAttachment?

  func setCrash(_ crash: ReportCrashAttachment?) {
    crashFile = crash.flatMap { $0.tooLarge ? nil : DewReportAttachment(kind: .crash, name: $0.name, text: $0.redacted) }
  }

  var includeHealth = true
  var includeProblems = true
  var includeLog = true
  var includeDumps = false
  var includePayloads = false
  var includeSlow = true

  var problems: [String] { FlightJournal.problems(in: events) }
  var dumpBytes: Int { dumps.reduce(0) { $0 + $1.bytes } }
  var payloadBytes: Int { payloads.reduce(0) { $0 + $1.bytes } }

  /// The log being read, from when the sheet opens: Send waits for it (`waitForLog`).
  private var logReading: Task<Void, Never>?

  func load(_ source: (any ReportDiagnosticsSource)?, slow wantsSlow: Bool, now: Date = Date()) async {
    guard let source else { log = ""; return }
    let started = ContinuousClock.now
    let since = now.addingTimeInterval(-Self.window)
    // The log first, the slowest part (macOS's log store), and shown as soon as it's in.
    let reading = Task { @MainActor in
      let text = await source.logText(since: since, limit: Self.logLimit)
      log = text
      logFile = text.isEmpty ? nil : DewReportAttachment(kind: .log, name: "dew-log.txt", text: text)
      FlightRecorder.time("log-ready", main: .zero, total: ContinuousClock.now - started, detail: "\(text.utf8.count) bytes")
    }
    logReading = reading
    takeFlight(source, since: since)
    FlightRecorder.time("sheet-rows", main: ContinuousClock.now - started, detail: "\(samples.count) samples, \(events.count) events")
    dumps = Self.sized(source.helperCrashDumps(since: now.addingTimeInterval(-Self.dumpWindow)).prefix(Self.dumpsAtMost))
    payloads = Self.sized(source.metricKitPayloads(since: now.addingTimeInterval(-Self.payloadWindow)).prefix(Self.payloadsAtMost))
    let payloadURLs = payloads.map(\.url)
    payloadFiles = await Task.detached(priority: .userInitiated) {
      payloadURLs.compactMap { url -> DewReportAttachment? in
        guard let data = try? Data(contentsOf: url) else { return nil }
        return DewReportAttachment(kind: .metrickit, name: url.lastPathComponent,
                                   text: ReportRedaction.text(String(decoding: data, as: UTF8.self)), contentType: "application/json")
      }
    }.value
    if wantsSlow {
      capturingSlow = true
      slow = await source.captureSlow()
      slowFailed = slow.isEmpty
      capturingSlow = false
      // The quicker samples taken meanwhile, and the "slow" event.
      takeFlight(source, since: since)
    }
    await reading.value
    FlightRecorder.time("sheet-ready", main: .zero, total: ContinuousClock.now - started, detail: "log \(log?.utf8.count ?? 0) bytes")
  }

  /// How long Send waits for a log still being read, from the press. The read starts when the sheet opens; the
  /// slowest first read measured was 17 s (an hour back, on a Mac where only Dew's own process scope can be read).
  /// A var for E2E.
  static var logWait: Duration = .seconds(20)

  /// Send's wait: true once the log is in (at once if it is, or isn't wanted), false if `timeout` runs out first. Then
  /// the log row's file says so (`logNotReady`), so the report still goes.
  func waitForLog(timeout: Duration? = nil) async -> Bool {
    let timeout = timeout ?? Self.logWait
    guard includeLog, log == nil, let reading = logReading else { return true }
    // Whichever comes first. Not a task group: it would wait for the log anyway (awaiting the read can't be cancelled).
    let arrived: Bool = await withCheckedContinuation { continuation in
      let race = Race()
      Task { @MainActor in
        await reading.value
        race.finish(true, continuation)
      }
      Task { @MainActor in
        try? await Task.sleep(for: timeout)
        race.finish(false, continuation)
      }
    }
    if !arrived || log == nil {
      logFile = DewReportAttachment(kind: .log, name: "dew-log.txt", text: Self.logNotReady(after: timeout))
      return false
    }
    return true
  }

  /// The first of two to finish resumes the wait; the other does nothing.
  private final class Race {
    private var done = false
    func finish(_ value: Bool, _ continuation: CheckedContinuation<Bool, Never>) {
      guard !done else { return }
      done = true
      continuation.resume(returning: value)
    }
  }

  static func logNotReady(after timeout: Duration) -> String {
    "Dew's log wasn't ready: macOS was still reading it \(timeout.components.seconds) s after Send."
  }

  private func takeFlight(_ source: any ReportDiagnosticsSource, since: Date) {
    samples = source.healthSamples(since: since)
    events = source.journalEvents(since: since)
    healthFile = ReportFlightData.healthAttachment(samples)
    journalFile = ReportFlightData.journalAttachment(events)
  }

  static func sized(_ urls: some Sequence<URL>) -> [(url: URL, bytes: Int)] {
    urls.map { ($0, (try? $0.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
      .filter { $0.1 > 0 && $0.1 <= DewReportLimits.attachment }
  }

  /// The ticked files that are already built, in the sheet's order (no dumps).
  private func built(crash: ReportCrashAttachment?, includeCrash: Bool) -> [DewReportAttachment] {
    var out: [DewReportAttachment] = []
    if includeHealth, let healthFile { out.append(healthFile) }
    if includeProblems, let journalFile { out.append(journalFile) }
    if includeLog, let logFile { out.append(logFile) }
    if includeSlow { out += slow }
    if includeCrash, crash != nil, let crashFile { out.append(crashFile) }
    if includePayloads { out += payloadFiles }
    return out
  }

  /// What's ticked, as the cap counts it: bytes as stored (a dump's file size) and how many files. Cheap: sizes only.
  func selection(crash: ReportCrashAttachment?, includeCrash: Bool) -> (bytes: Int, count: Int) {
    let files = built(crash: crash, includeCrash: includeCrash)
    let dumpsChosen = includeDumps ? dumps : []
    return (files.reduce(0) { $0 + $1.bytes } + dumpsChosen.reduce(0) { $0 + $1.bytes }, files.count + dumpsChosen.count)
  }

  /// The files to send (Send, See everything): what's built, and the ticked dumps read now.
  func attachments(crash: ReportCrashAttachment?, includeCrash: Bool) -> [DewReportAttachment] {
    var out = built(crash: crash, includeCrash: includeCrash)
    if includeDumps {
      for dump in dumps {
        guard let data = try? Data(contentsOf: dump.url) else { continue }
        out.append(DewReportAttachment(kind: .minidump, name: dump.url.lastPathComponent, data: data))
      }
    }
    return out
  }

  static func size(_ bytes: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file) }
}

/// The last two hours of Dew's memory, CPU and energy, small, one chart each.
struct ReportHealthChart: View {
  let samples: [HealthSample]
  @Environment(Palette.self) private var palette

  private var rated: [HealthSample] { samples.filter { $0.interval > 0 } }

  var body: some View {
    HStack(spacing: 14) {
      chart("Memory", value: ByteCountFormatter.string(fromByteCount: Int64(samples.last?.footprint ?? 0), countStyle: .memory),
            points: samples.map { ($0.time, Double($0.footprint) / 1_073_741_824) })
      chart("CPU", value: "\(Int((rated.last?.cpu ?? 0).rounded())) %", points: rated.map { ($0.time, $0.cpu) })
      chart("Energy", value: energyNow, points: rated.map { ($0.time, Double($0.energy) / max(1, $0.interval)) })
    }
    .frame(height: 46)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("report.healthChart")
  }

  /// Energy has no unit yet (the kernel's billed energy): now against the two hours' average.
  private var energyNow: String {
    let rates = rated.map { Double($0.energy) / max(1, $0.interval) }
    guard let last = rates.last, !rates.isEmpty else { return "–" }
    let average = rates.reduce(0, +) / Double(rates.count)
    guard average > 0 else { return "–" }
    return "\(String(format: "%.1f", last / average))× avg"
  }

  private func chart(_ title: String, value: String, points: [(Date, Double)]) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      HStack(spacing: 4) {
        Text(title).foregroundStyle(.secondary)
        Spacer(minLength: 0)
        Text(value).monospacedDigit()
      }
      .font(.caption)
      Chart(points.indices, id: \.self) { i in
        AreaMark(x: .value("Time", points[i].0), y: .value(title, points[i].1))
          .foregroundStyle(palette.accent.opacity(0.18))
        LineMark(x: .value("Time", points[i].0), y: .value(title, points[i].1))
          .foregroundStyle(palette.accent)
          .lineStyle(StrokeStyle(lineWidth: 1.2))
      }
      .chartXAxis(.hidden)
      .chartYAxis(.hidden)
    }
    .frame(maxWidth: .infinity)
  }
}
