import XCTest
@testable import DewCore

/// The flight recorder: samples from censuses, the journal, the file that keeps 24 hours, and what a report's text
/// loses before it's sent.
@MainActor
final class FlightRecorderTests: XCTestCase {
  private func process(_ pid: Int32, _ type: String, mb: UInt64, ticks: UInt64 = 0, energy: UInt64 = 0, wakeups: UInt64 = 0,
                       extension isExtension: Bool = false) -> ProcessCensus.Process {
    var p = ProcessCensus.Process(pid: pid, type: type, footprintBytes: mb << 20)
    p.cpuTicks = ticks; p.billedEnergy = energy; p.wakeups = wakeups; p.isExtension = isExtension
    return p
  }

  // MARK: Samples

  func testRatesComeFromTheChangeSinceTheLastCensus() {
    var sampler = HealthSampler(nanosPerTick: 1)
    let t0 = Date(timeIntervalSince1970: 1_000)
    let first = sampler.sample(ProcessCensus(processes: [process(1, "", mb: 300, ticks: 5_000_000_000)]), at: t0)
    XCTAssertEqual(first.interval, 0, "a first sample has no rates")
    XCTAssertEqual(first.group(.browser)?.cpu, 0)
    XCTAssertEqual(first.footprint, 300 << 20)

    // 30 s later: the browser used 15 s of CPU (50 % of a core); a renderer that started meanwhile counts from zero.
    let second = sampler.sample(ProcessCensus(processes: [
      process(1, "", mb: 320, ticks: 20_000_000_000, energy: 900, wakeups: 600),
      process(2, "renderer", mb: 100, ticks: 3_000_000_000),
      process(3, "renderer", mb: 50, extension: true),
      process(4, "gpu-process", mb: 80),
      process(5, "utility", mb: 20),
      process(6, "crashpad-handler", mb: 5),
    ]), at: t0.addingTimeInterval(30))
    XCTAssertEqual(second.interval, 30)
    XCTAssertEqual(second.group(.browser)?.cpu, 50)
    XCTAssertEqual(second.group(.browser)?.energy, 900)
    XCTAssertEqual(second.group(.browser)?.wakeups, 20)
    XCTAssertEqual(second.group(.renderer)?.cpu, 10)
    XCTAssertEqual(second.groups.map(\.kind), [.browser, .renderer, .gpu, .utility, .extensionProcess, .other])
    XCTAssertEqual(second.group(.extensionProcess)?.count, 1, "an extension's renderer is counted apart")
    XCTAssertEqual(second.cpu, 60)
  }

  func testTheLargestRenderersCarryTheirSiteOnly() {
    var sampler = HealthSampler(nanosPerTick: 1)
    let renderers = (10..<17).map { process(Int32($0), "renderer", mb: UInt64($0) * 10) }
    let sample = sampler.sample(ProcessCensus(processes: renderers), at: Date(),
                                labels: [16: .init(site: "example.com", shown: true), 15: .init(site: "a.com +2", shown: false)])
    XCTAssertEqual(sample.renderers.count, 5)
    XCTAssertEqual(sample.renderers.map(\.footprint), [160, 150, 140, 130, 120].map { UInt64($0) << 20 })
    XCTAssertEqual(sample.renderers.map(\.site), ["example.com", "a.com +2", nil, nil, nil])
    XCTAssertEqual(sample.renderers.map(\.shown), [true, false, nil, nil, nil])
    XCTAssertNil(sample.busiest, "a first sample has no rates")
  }

  /// A renderer busy for a while needn't be one of the largest: the sample names the busiest by CPU too, with what Dew
  /// knows of its page; nothing when no renderer is busy.
  func testTheBusiestRendererIsNamedByCPU() {
    var sampler = HealthSampler(nanosPerTick: 1)
    let t0 = Date(timeIntervalSince1970: 1_000)
    let large = (10..<16).map { process(Int32($0), "renderer", mb: 500) }
    let labels: [Int32: HealthSample.RendererLabel] = [20: .init(site: "busy.example", shown: false)]
    _ = sampler.sample(ProcessCensus(processes: large + [process(20, "renderer", mb: 90)]), at: t0, labels: labels)
    // 30 s on: the small renderer used 30 s of CPU (a whole core), a large one 0.6 s (2 %); an extension more than both.
    let busy = sampler.sample(ProcessCensus(processes: large.map { p in var p = p; if p.pid == 10 { p.cpuTicks = 600_000_000 }; return p } + [
      process(20, "renderer", mb: 120, ticks: 30_000_000_000),
      process(30, "renderer", mb: 40, ticks: 60_000_000_000, extension: true),
    ]), at: t0.addingTimeInterval(30), labels: labels)
    XCTAssertFalse(busy.renderers.contains { $0.footprint == 120 << 20 }, "not among the largest")
    XCTAssertEqual(busy.busiest, .init(site: "busy.example", footprint: 120 << 20, cpu: 100, shown: false))
    XCTAssertEqual(busy.renderers.first { $0.cpu == 2 }?.footprint, 500 << 20, "the largest carry their CPU too")

    var asked: [Int32] = []
    let keep: (Int32) -> HealthSample.Keep? = { pid in
      asked.append(pid)
      return .init(favorite: true, keepLoaded: false, reasons: ["edits"])
    }
    let idle = sampler.sample(ProcessCensus(processes: large + [process(20, "renderer", mb: 120, ticks: 30_600_000_000)]),
                              at: t0.addingTimeInterval(60), labels: labels, keep: keep)
    XCTAssertNil(idle.busiest, "2 % of a core isn't busy")
    XCTAssertEqual(asked, [], "a quiet sample asks nothing of what keeps pages loaded")

    // What keeps its pages loaded is asked of the busiest renderer alone, and says only what applies.
    let kept = sampler.sample(ProcessCensus(processes: large + [process(20, "renderer", mb: 120, ticks: 60_600_000_000)]),
                              at: t0.addingTimeInterval(90), labels: labels, keep: keep)
    XCTAssertEqual(asked, [20])
    XCTAssertEqual(kept.busiest?.favorite, true)
    XCTAssertNil(kept.busiest?.keepLoaded, "not marked Keep loaded: left out")
    XCTAssertEqual(kept.busiest?.kept, ["edits"])
    XCTAssertTrue(kept.renderers.allSatisfy { $0.favorite == nil && $0.kept == nil }, "the largest don't carry it")
    let json = String(decoding: try! FlightRecorder.encoder().encode(kept.busiest), as: UTF8.self)
    XCTAssertTrue(json.contains(#""f":true"#) && json.contains(#""kr":["edits"]"#) && !json.contains(#""kl""#), json)
  }

  /// A heavy sample, every field filled: all six kinds, renderers of several GB with CPU and long sites, a busiest renderer
  /// that isn't among the largest, a Mac on battery, every count.
  func testASampleIsSmall() throws {
    var sampler = HealthSampler(nanosPerTick: 1)
    func census(_ step: UInt64) -> ProcessCensus {
      var processes = [process(1, "", mb: 900, ticks: step * 3_456_789_123, energy: step * 987_654_321, wakeups: step * 4_321)]
      processes += (2..<40).map { process(Int32($0), "renderer", mb: 3_800 - UInt64($0) * 90, ticks: step * UInt64($0) * 123_456_789,
                                          energy: step * 12_345_678, wakeups: step * 987) }
      processes += [process(40, "renderer", mb: 120, ticks: step * 29_876_543_210, wakeups: step * 2_345)]
      processes += [process(41, "gpu-process", mb: 700, ticks: step * 2_345_678_901, energy: step * 98_765_432, wakeups: step * 3_456),
                    process(42, "utility", mb: 100, ticks: step * 123_456_789, wakeups: step * 99),
                    process(43, "renderer", mb: 800, ticks: step * 345_678_901, wakeups: step * 77, extension: true),
                    process(44, "crashpad-handler", mb: 5, ticks: step * 1_234_567)]
      return ProcessCensus(processes: processes.map { p in
        var p = p; p.diskReadBytes = step * 5_713_920; p.diskWrittenBytes = step * 3_936_256; return p
      })
    }
    let labels = Dictionary(uniqueKeysWithValues: (2..<41).map {
      (Int32($0), HealthSample.RendererLabel(site: "a-long-site-name-\($0).example.com +2", shown: $0 == 2))
    })
    _ = sampler.sample(census(1), at: Date(timeIntervalSince1970: 1_796_758_950.9))
    let sample = sampler.sample(census(2), at: Date(timeIntervalSince1970: 1_796_758_981.3),
                                mac: .init(thermal: 1, lowPower: true, onBattery: true, pressure: 2, sinceWake: 7_658.865_762_948_99),
                                dew: .init(windows: 3, workspaces: 7, pages: 206, loaded: 47, media: 1, agents: 1), labels: labels,
                                keep: { _ in .init(favorite: true, keepLoaded: true, reasons: ["notifications", "picture-in-picture"]) })
    XCTAssertNotNil(sample.busiest?.kept)
    XCTAssertEqual(sample.groups.count, 6)
    let bytes = try FlightRecorder.encoder().encode(sample).count
    XCTAssertLessThan(bytes, 1_500, "about 1.2 KB a sample at most (\(bytes))")
  }

  // MARK: Journal

  func testTheJournalKeepsTheLast2000() {
    let journal = FlightJournal()
    for i in 0..<2_010 { journal.note(.pageCrashed, at: Date(timeIntervalSince1970: Double(i))) }
    let events = journal.events()
    XCTAssertEqual(events.count, FlightJournal.capacity)
    XCTAssertEqual(events.first?.time, Date(timeIntervalSince1970: 10))
  }

  func testEarlierRunsComeBeforeThisRunsEvents() {
    let journal = FlightJournal()
    journal.note(.launched, at: Date(timeIntervalSince1970: 100))
    journal.restore([JournalEvent(time: Date(timeIntervalSince1970: 50), kind: .quit),
                     JournalEvent(time: Date(timeIntervalSince1970: 150), kind: .wake)])
    XCTAssertEqual(journal.events().map(\.kind), [.quit, .launched], "an earlier run's event can't be later than this run's first")
  }

  func testSitesAndProblems() {
    XCTAssertEqual(FlightJournal.site(of: URL(string: "https://www.example.com/a/b?token=1#x")), "example.com")
    XCTAssertNil(FlightJournal.site(of: URL(string: "file:///Users/ada/a.html")))
    XCTAssertNil(FlightJournal.site(of: URL(string: "dew://settings")))
    let events: [JournalEvent] = [.init(kind: .pageNotResponding), .init(kind: .pageNotResponding), .init(kind: .memoryRelief),
                                  .init(kind: .wake), .init(kind: .launched)]
    XCTAssertEqual(FlightJournal.problems(in: events), ["2 pages stopped responding", "1 memory clean-up"])
    XCTAssertEqual(FlightJournal.problems(in: [.init(kind: .wake)]), [])
    let note = JournalEvent(kind: .error, note: String(repeating: "x", count: 200)).note
    XCTAssertEqual(note?.count, FlightJournal.noteLimit)
  }

  func testJournalLines() {
    let utc = TimeZone(identifier: "UTC")!
    let text = ReportFlightData.journalText([
      JournalEvent(time: Date(timeIntervalSince1970: 0), kind: .pageNotResponding, site: "example.com"),
      JournalEvent(time: Date(timeIntervalSince1970: 60), kind: .memoryRelief, count: 3, bytes: 512 << 20, note: "warning"),
      JournalEvent(time: Date(timeIntervalSince1970: 61), kind: .freeze, note: MainFreeze(time: .now, ms: 412, lines: []).lengthNote),
    ], timeZone: utc)
    XCTAssertEqual(text, """
      1970-01-01 00:00:00 +00:00 A page stopped responding (example.com)
      1970-01-01 00:01:00 +00:00 Memory clean-up (3 pages, 512 MB, warning)
      1970-01-01 00:01:01 +00:00 Dew froze (0.41 s)

      """)
  }

  // MARK: The file

  func testTheFileKeeps24HoursAndComesBack() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("FlightRecorderTests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("flight.jsonl")
    var now = Date(timeIntervalSince1970: 1_000_000)
    let journal = FlightJournal()
    let recorder = FlightRecorder(folder: folder, journal: journal, clock: { now })
    let census = ProcessCensus(processes: [process(1, "", mb: 200)])
    for _ in 0..<5 {
      recorder.record(census, mac: .init(), dew: .init())
      now = now.addingTimeInterval(30)
    }
    XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "written every 5 minutes")
    journal.note(.pageCrashed, site: "example.com", at: now)
    recorder.add(MainFreeze(time: now, ms: 412, lines: ["main thread held 0.41 s", "  3 Dew +0x1a2b"]))
    recorder.saveNow()
    let firstWrite = try Data(contentsOf: file).count
    recorder.record(census, mac: .init(), dew: .init())
    recorder.saveNow()
    let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
    XCTAssertGreaterThan(try Data(contentsOf: file).count, firstWrite, "appended, not rewritten")
    XCTAssertEqual(lines.filter { $0.hasPrefix("{\"s\"") }.count, 6, "each sample once")
    XCTAssertEqual(lines.filter { $0.hasPrefix("{\"e\"") }.count, 1, "each event once")
    XCTAssertEqual(lines.filter { $0.hasPrefix("{\"f\"") }.count, 1, "each freeze once")

    // The next launch, 23 hours on: everything is still there, and the file is rewritten with only that.
    now = now.addingTimeInterval(23 * 3600)
    let journal2 = FlightJournal()
    let next = FlightRecorder(folder: folder, journal: journal2, clock: { now })
    next.load()
    XCTAssertEqual(next.samples.count, 6)
    XCTAssertEqual(journal2.events().map(\.site), ["example.com"])
    XCTAssertEqual(next.freezes.map(\.lines), [["main thread held 0.41 s", "  3 Dew +0x1a2b"]], "freezes come back too")
    XCTAssertEqual(next.spans.count, 1, "the earlier run's span")

    // Past a day on: older samples go as new ones come.
    now = now.addingTimeInterval(3_700)
    next.record(census, mac: .init(), dew: .init())
    XCTAssertEqual(next.samples.count, 1)
    XCTAssertEqual(next.samples(since: now.addingTimeInterval(-60)).count, 1)
    next.add(MainFreeze(time: now, ms: 300, lines: []))
    XCTAssertEqual(next.freezes.map(\.ms), [300], "and the day-old freeze with them")
  }

  /// A report's freezes.txt: newest first, whole records within the cap, redacted like the log, none without freezes.
  func testTheFreezesFileIsNewestFirstRedactedAndCapped() throws {
    XCTAssertNil(ReportFlightData.freezesAttachment([], totals: nil), "no recorder: no file")
    let utc = TimeZone(identifier: "UTC")!
    let old = MainFreeze(time: Date(timeIntervalSince1970: 0), ms: 300, lines: ["main thread held 0.30 s"])
    let new = MainFreeze(time: Date(timeIntervalSince1970: 60), ms: 410,
                         lines: ["main thread held 0.41 s", "  2 Dew +0x10 https://mail.example.com/u/0/#inbox?x=1"])
    let file = try XCTUnwrap(ReportFlightData.freezesAttachment([old, new], totals: nil, timeZone: utc))
    XCTAssertEqual(file.kind, .sample)
    XCTAssertEqual(file.name, "freezes.txt")
    let text = try XCTUnwrap(file.text)
    let newAt = try XCTUnwrap(text.range(of: "Freeze at 1970-01-01 00:01:00 +00:00 (0.41 s)"))
    let oldAt = try XCTUnwrap(text.range(of: "Freeze at 1970-01-01 00:00:00 +00:00 (0.30 s)"))
    XCTAssertLessThan(newAt.lowerBound, oldAt.lowerBound, "newest first")
    XCTAssertFalse(text.contains("/u/0"), "redacted: an address keeps its site only")
    XCTAssertTrue(text.contains("https://mail.example.com"))
    // Room for the newest only: the older one is left out, and the file says so.
    let header = try XCTUnwrap(ReportFlightData.freezesAttachment([new], totals: nil, timeZone: utc)?.text)
    let capped = try XCTUnwrap(ReportFlightData.freezesAttachment([old, new], totals: nil, timeZone: utc, limit: header.utf8.count + 10)?.text)
    XCTAssertTrue(capped.contains("(0.41 s)"))
    XCTAssertFalse(capped.contains("(0.30 s)"))
    XCTAssertTrue(capped.contains("1 older freeze left out"))
  }

  /// Every report carries the recorder's totals, with or without a record in the last day: freezes by length (recorded
  /// or only counted) and how late each kind of input reached the main thread, in the engine's bucket order.
  func testTheFreezesFileStartsWithTheTotalsAndGoesWithNoRecords() throws {
    let utc = TimeZone(identifier: "UTC")!
    XCTAssertNil(MainFreezeTotals(engineStats: ["installed": false]), "no recorder: no totals")
    let stats: [String: Any] = [
      "installed": true, "since": Date(timeIntervalSince1970: 0), "freezes": 3, "longestMs": 1420.0, "recorded": 2,
      "notRecorded": 1, "nestedWaits": 4,
      "freezeLengthNames": ["250-500ms", "0.5-1s", "1-2s"], "freezeLengths": ["1-2s": 1, "250-500ms": 2, "0.5-1s": 0],
      "delayNames": ["<16ms", "<250ms", ">=1s"],
      "input": ["click": ["count": 0, "delays": [String: Int](), "maxMs": 0.0],
                "key": ["count": 12, "delays": ["<16ms": 9, "<250ms": 2, ">=1s": 1], "maxMs": 1406.0]],
    ]
    let totals = try XCTUnwrap(MainFreezeTotals(engineStats: stats))
    let text = try XCTUnwrap(ReportFlightData.freezesAttachment([], totals: totals, timeZone: utc)?.text)
    XCTAssertTrue(text.contains("Since Dew started (1970-01-01 00:00:00 +00:00):"))
    XCTAssertTrue(text.contains("  3 freezes: 250-500ms 2, 0.5-1s 0, 1-2s 1; longest 1.42 s\n"))
    XCTAssertTrue(text.contains("  2 recorded with stacks, 1 counted only (past six an hour)\n"))
    XCTAssertTrue(text.contains("  4 waits in a menu or modal window, not counted as freezes\n"))
    XCTAssertTrue(text.contains("  key presses 12: <16ms 9, <250ms 2, >=1s 1; worst 1406 ms\n  clicks 0\n"), "key first, then clicks")
    XCTAssertTrue(text.contains("No freezes recorded in the last day."))
  }

  /// Another account's data opens while the file is still being read: the old account's events don't reach the shared
  /// journal, and its file isn't rewritten.
  func testALoadThatComesBackAfterASwitchIsDropped() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("FlightRecorderTests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("flight.jsonl")
    let now = Date(timeIntervalSince1970: 1_000_000)
    let earlier = FlightJournal(records: true)
    let first = FlightRecorder(folder: folder, journal: earlier, clock: { now })
    first.record(ProcessCensus(processes: [process(1, "", mb: 200)]), mac: .init(), dew: .init())
    earlier.note(.pageCrashed, site: "mail.example.com", at: now)
    first.saveNow()
    let written = try Data(contentsOf: file)

    let shared = FlightJournal(records: true)
    let next = FlightRecorder(folder: folder, journal: shared, clock: { now.addingTimeInterval(60) })
    let loading = Task { await next.loadInBackground() }
    next.stop()  // the switch, before the parse comes back
    await loading.value
    FlightRecorder.waitForWrites()
    XCTAssertTrue(next.stopped)
    XCTAssertEqual(shared.events(), [], "the old account's events stay out of the journal")
    XCTAssertEqual(next.samples.count, 0)
    XCTAssertEqual(try Data(contentsOf: file), written, "the file isn't rewritten")

    // Without the switch, the same load brings them back.
    let again = FlightJournal(records: true)
    let open = FlightRecorder(folder: folder, journal: again, clock: { now.addingTimeInterval(60) })
    await open.loadInBackground()
    XCTAssertEqual(again.events().map(\.site), ["mail.example.com"])
  }

  func testAJournalThatDoesntRecordKeepsNothing() {
    let off = FlightJournal(records: false)
    off.note(.pageCrashed, site: "example.com")
    off.restore([JournalEvent(time: Date(), kind: .pageCrashed, site: "example.org")])
    XCTAssertEqual(off.events(), [])
  }

  /// Crashpad's dumps are the process's, every account's: a report offers one only if it was written while this
  /// account's data was open (this run, or an earlier one on this account).
  func testItKnowsWhenThisAccountsDataWasOpen() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("FlightRecorderTests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    var now = Date(timeIntervalSince1970: 1_000_000)
    let first = FlightRecorder(folder: folder, journal: FlightJournal(), clock: { now })
    first.load()
    now = now.addingTimeInterval(600)
    first.saveNow()   // open 1,000,000 … 1,000,600 (then another account's data, or Dew quit)
    now = now.addingTimeInterval(3600)
    let second = FlightRecorder(folder: folder, journal: FlightJournal(), clock: { now })
    second.load()
    XCTAssertTrue(second.wasOpen(at: Date(timeIntervalSince1970: 1_000_300)), "during the earlier span")
    XCTAssertFalse(second.wasOpen(at: Date(timeIntervalSince1970: 1_002_000)), "between the two: another account's, or nobody's")
    XCTAssertTrue(second.wasOpen(at: now), "now")
    XCTAssertFalse(second.wasOpen(at: now.addingTimeInterval(10)), "not the future")
  }

  /// A run that crashed (or was force-quit) wrote its span last up to 5 minutes before: the dump of the crash that ended
  /// it still counts. A run that quit or switched closed its span where it ended.
  func testACrashedRunsLastMinutesStillCount() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("FlightRecorderTests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    var now = Date(timeIntervalSince1970: 1_000_000)
    let crashed = FlightRecorder(folder: folder, journal: FlightJournal(), clock: { now })
    crashed.load()
    now = now.addingTimeInterval(600)
    crashed.save()   // the last write; then the crash, 4 minutes on
    let crashTime = now.addingTimeInterval(240)
    now = now.addingTimeInterval(3600)
    FlightRecorder.waitForWrites()   // the crashed run's last write landed before the next launch reads
    let next = FlightRecorder(folder: folder, journal: FlightJournal(), clock: { now })
    next.load()
    XCTAssertEqual(next.spans.count, 1)
    XCTAssertTrue(next.wasOpen(at: crashTime), "the crash's dump, after the last write")

    // Quit cleanly: closed where it ended.
    let folder2 = FileManager.default.temporaryDirectory.appendingPathComponent("FlightRecorderTests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder2) }
    now = Date(timeIntervalSince1970: 2_000_000)
    let quit = FlightRecorder(folder: folder2, journal: FlightJournal(), clock: { now })
    quit.load()
    now = now.addingTimeInterval(600)
    quit.saveNow()
    FlightRecorder.waitForWrites()
    now = now.addingTimeInterval(3600)
    let after = FlightRecorder(folder: folder2, journal: FlightJournal(), clock: { now })
    after.load()
    XCTAssertFalse(after.wasOpen(at: Date(timeIntervalSince1970: 2_000_840)), "after a quit, nothing more is this account's")
  }

  /// Opened in place of another account's data: that account's renderers can still crash as they close.
  func testASwitchsFirstSecondsArentThisAccounts() {
    var now = Date(timeIntervalSince1970: 1_000_000)
    let recorder = FlightRecorder(folder: nil, journal: FlightJournal(), openedBySwitch: true, clock: { now })
    now = now.addingTimeInterval(60)
    XCTAssertFalse(recorder.wasOpen(at: Date(timeIntervalSince1970: 1_000_003)), "the other account's last crash")
    XCTAssertTrue(recorder.wasOpen(at: Date(timeIntervalSince1970: 1_000_030)))
    let launched = FlightRecorder(folder: nil, journal: FlightJournal(), clock: { now })
    XCTAssertTrue(launched.wasOpen(at: now), "a launch has no grace")
  }

  func testAWriteHappensOnTheTickFiveMinutesOn() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("FlightRecorderTests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    var now = Date(timeIntervalSince1970: 1_000_000)
    let recorder = FlightRecorder(folder: folder, journal: FlightJournal(), clock: { now })
    let census = ProcessCensus(processes: [process(1, "", mb: 200)])
    for _ in 0...10 {
      recorder.record(census, mac: .init(), dew: .init())
      now = now.addingTimeInterval(30)
    }
    let file = folder.appendingPathComponent("flight.jsonl")
    let deadline = Date().addingTimeInterval(5)
    while !FileManager.default.fileExists(atPath: file.path), Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
    XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
  }

  /// Real numbers from this Mac (the census of this process, the Mac's state): the health file still parses.
  func testARealSampleMakesAHealthFile() async throws {
    var sampler = HealthSampler()
    _ = sampler.sample(ProcessCensus.current(), at: Date(), mac: MacHealth.current())
    try await Task.sleep(for: .milliseconds(300))
    let sample = sampler.sample(ProcessCensus.current(), at: Date(), mac: MacHealth.current(), dew: .init(windows: 1))
    let attachment = try XCTUnwrap(ReportFlightData.healthAttachment([sample, sample]))
    let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(attachment.text!.utf8)) as? [String: Any], attachment.text!)
    XCTAssertEqual((json["samples"] as? [Any])?.count, 2, attachment.text!)
  }

  // MARK: Report text

  func testReportTextLosesAddressesNamesEmailsAndTokens() {
    let text = """
      2026-11-10 14:02:11.123 [runtime] notice: loaded https://mail.example.com/u/0/#inbox?code=abc in /Users/ada/Library/x
      opened file:///Users/ada/Documents/plan.pdf
      for ada@example.com, Ada Lovelace
      token fake_key_0000_not_a_secret_0000_test and binary 4C4C4407-5555-3144-A1F2-0123456789AB
      """
    let out = ReportRedaction.text(text, home: "/Users/ada", userName: "ada", fullName: "Ada Lovelace")
    XCTAssertFalse(out.contains("/u/0"))
    XCTAssertFalse(out.contains("code=abc"))
    XCTAssertTrue(out.contains("https://mail.example.com in ~/…"), out)
    XCTAssertFalse(out.contains("Library/x"), "a path in the home folder loses its names")
    XCTAssertFalse(out.contains("ada@example.com"))
    XCTAssertTrue(out.contains("<email>"))
    XCTAssertFalse(out.contains("Ada Lovelace"))
    XCTAssertFalse(out.contains("fake_key"))
    XCTAssertTrue(out.contains("<token>"))
    XCTAssertTrue(out.contains("4C4C4407-5555-3144-A1F2-0123456789AB"), "a binary's UUID stays, for symbolication")
    XCTAssertFalse(out.contains("plan.pdf"), "a file address loses its path")
  }

  func testReportTextLosesCredentialsBareAddressesAndData() {
    let text = """
      fetch https://ada:hunter2@api.example.com/v1?x=1 then www.example.org/inbox/42?id=7
      an image data:image/png;base64,iVBORw0KGgoAAAANSUhEUg and mailto:ada@example.com
      binary /Applications/Dew.app/Contents/Frameworks/Dew Helper.app/Contents/MacOS/Dew Helper version 0.0.41
      """
    let out = ReportRedaction.text(text, home: "/Users/ada", userName: "ada", fullName: "")
    XCTAssertFalse(out.contains("hunter2"), out)
    XCTAssertFalse(out.contains("ada:"), out)
    XCTAssertTrue(out.contains("https://api.example.com then"), out)
    XCTAssertTrue(out.contains("www.example.org"), out)
    XCTAssertFalse(out.contains("inbox/42"), out)
    XCTAssertFalse(out.contains("iVBOR"), out)
    XCTAssertFalse(out.contains("ada@example.com"), out)
    XCTAssertTrue(out.contains("Dew Helper.app/Contents/MacOS/Dew Helper"), "bundle paths stay")
    XCTAssertTrue(out.contains("0.0.41"))
  }

  func testHomePathsWithSpacesAndExtensionsLoseTheirNames() {
    let text = """
      opened /Users/ada/Documents/Bank Statement 2026.pdf
      "path": "/Users/ada/Desktop/Tax Return.numbers", "size": 3
      loaded chrome-extension://abcdefghijklmnopabcdefghijklmnop/popup.html
      """
    let out = ReportRedaction.text(text, home: "/Users/ada", userName: "ada", fullName: "")
    XCTAssertFalse(out.contains("Statement"), out)
    XCTAssertFalse(out.contains("Tax Return"), out)
    XCTAssertTrue(out.contains(#""path": "~/…", "size": 3"#), "a quoted path ends at its quote: \(out)")
    XCTAssertFalse(out.contains("abcdefghijklmnop"), out)
    XCTAssertTrue(out.contains("chrome-extension://<extension>"), out)
  }

  /// A path ends where the message goes on: what was logged after it stays.
  func testAHomePathEndsWhereTheMessageGoesOn() {
    func r(_ t: String) -> String { ReportRedaction.text(t, home: "/Users/ada", userName: "ada", fullName: "") }
    XCTAssertEqual(r("write failed (/Users/ada/Library/Application Support/Dew/session.db): disk I/O error (code 10), 3 queued batch(es)"),
                   "write failed (~/…): disk I/O error (code 10), 3 queued batch(es)")
    XCTAssertEqual(r("NSFilePath=/Users/ada/Downloads/a b.zip, NSUnderlyingError=0x6000 {Error Domain=NSPOSIXErrorDomain Code=13}"),
                   "NSFilePath=~/…, NSUnderlyingError=0x6000 {Error Domain=NSPOSIXErrorDomain Code=13}")
    XCTAssertEqual(r("moved /Users/ada/Downloads/x.zip to the trash; 2 pages freed"), "moved ~/…; 2 pages freed")
    XCTAssertEqual(r("saved /Users/ada/Downloads/Report (1).pdf"), "saved ~/…", "brackets inside a name are the name's")
    XCTAssertEqual(r("opened file:///Users/ada/Downloads/Bank Statement 2026.pdf"), "opened file://~", "a file address too")
  }

  /// A crashed run's span reaches past its last write, but never into the next launch's time (another account's,
  /// perhaps): the launches every account shares clip it.
  func testACrashedRunStopsAtTheNextLaunch() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("FlightRecorderTests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    var now = Date(timeIntervalSince1970: 1_000_000)
    let crashed = FlightRecorder(folder: folder, journal: FlightJournal(), clock: { now })
    crashed.load()
    now = now.addingTimeInterval(600)
    crashed.save()
    FlightRecorder.waitForWrites()
    // Relaunched 2 minutes after the last write, into another account; this account opens again an hour on.
    let otherLaunch = Date(timeIntervalSince1970: 1_000_720)
    now = now.addingTimeInterval(3600)
    let next = FlightRecorder(folder: folder, journal: FlightJournal(), launches: [Date(timeIntervalSince1970: 1_000_000), otherLaunch, now], clock: { now })
    next.load()
    XCTAssertTrue(next.wasOpen(at: Date(timeIntervalSince1970: 1_000_700)), "before the next launch: still this run's")
    XCTAssertFalse(next.wasOpen(at: Date(timeIntervalSince1970: 1_000_800)), "after it: the other account's run")
  }

  func testTheHealthFileSaysWhatItsKeysMean() throws {
    var sampler = HealthSampler(nanosPerTick: 1)
    let sample = sampler.sample(ProcessCensus(processes: [process(1, "", mb: 10)]), at: Date(timeIntervalSince1970: 5))
    let attachment = try XCTUnwrap(ReportFlightData.healthAttachment([sample]))
    XCTAssertEqual(attachment.kind, .health)
    let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(attachment.text!.utf8)) as? [String: Any])
    XCTAssertEqual((json["legend"] as? [String: String])?["mem"], "footprint bytes")
    XCTAssertEqual((json["samples"] as? [Any])?.count, 1)
    XCTAssertNil(ReportFlightData.healthAttachment([]))
  }
}
