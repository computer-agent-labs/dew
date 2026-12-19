import XCTest
@testable import DewCore

/// Task Manager's list from a census: which extension a process is, a process's own words, and CPU between two lists.
final class TaskListTests: XCTestCase {
  /// An extension is named by the engine ids of the processes it runs in (`--renderer-client-id`, as the engine gives
  /// them), never by guessing, one row a process; an extension process no extension names is still listed and can end,
  /// and an extension with no process running isn't a row.
  func testAnExtensionIsNamedByTheEngineIdsOfItsProcesses() {
    let extensions = [TaskList.Extension(id: "reader", name: "Reader", clientIDs: [7, 9]),
                      TaskList.Extension(id: "idle", name: "Idle", clientIDs: [])]
    func renderer(_ pid: Int32, client: Int, mb: UInt64) -> ProcessCensus.Process {
      var p = ProcessCensus.Process(pid: pid, type: "renderer", footprintBytes: mb << 20)
      p.isExtension = true
      p.clientID = client
      return p
    }
    let list = TaskList.make(census: ProcessCensus(processes: [renderer(20, client: 9, mb: 80), renderer(21, client: 12, mb: 40)]),
                             root: 1, cpu: [20: 2.5, 21: 0], pages: [], extensions: extensions)
    let reader = list.row("extension:reader:20")
    XCTAssertEqual(reader?.pids, [20])
    XCTAssertEqual(reader?.label, "Extension: Reader")
    XCTAssertEqual(reader?.endablePID, 20)
    XCTAssertEqual(reader?.cpu, 2.5)
    XCTAssertEqual(list.row("process:21")?.label, "Extension")
    XCTAssertEqual(list.row("process:21")?.endablePID, 21)
    XCTAssertNil(list.row("extension:idle"))
  }

  /// An extension whose copies run in two profiles is one row: the copies' memory, CPU and processes together, each copy
  /// under it (the shared profile's first) and End process ending both. One in a single profile, and an unnamed extension
  /// process, stay rows of their own.
  func testAnExtensionsCopiesInSeveralProfilesAreOneRow() {
    func renderer(_ pid: Int32, client: Int, mb: UInt64) -> ProcessCensus.Process {
      var p = ProcessCensus.Process(pid: pid, type: "renderer", footprintBytes: mb << 20)
      p.isExtension = true
      p.clientID = client
      return p
    }
    let work = ProfileKind.isolated(id: "work")
    var list = TaskList.make(
      census: ProcessCensus(processes: [renderer(20, client: 9, mb: 80), renderer(30, client: 12, mb: 40), renderer(40, client: 14, mb: 60),
                                        renderer(50, client: 15, mb: 10)]),
      root: 1, cpu: [20: 2.5, 30: 1, 40: 0, 50: 0], pages: [],
      extensions: [TaskList.Extension(id: "reader", name: "Reader", clientIDs: [12], profile: work),
                   TaskList.Extension(id: "reader", name: "Reader", clientIDs: [9]),
                   TaskList.Extension(id: "notes", name: "Notes", clientIDs: [14])])
    for i in list.rows.indices where list.rows[i].extensionProfile != nil {
      list.rows[i].profileName = list.rows[i].extensionProfile == work ? "Work" : "Personal"
    }
    XCTAssertTrue(list.runsInSeveralProfiles("reader"))
    XCTAssertFalse(list.runsInSeveralProfiles("notes"))

    let grouped = list.grouped
    XCTAssertEqual(grouped.map(\.id), ["extension:reader", "extension:notes:40", "process:50"])
    let reader = grouped[0]
    XCTAssertEqual(reader.label, "Extension: Reader")
    XCTAssertEqual(reader.memoryBytes, 120 << 20)
    XCTAssertEqual(reader.cpu, 3.5)
    XCTAssertEqual(reader.pids, [20, 30])
    XCTAssertEqual(reader.copies.map(\.profileName), ["Personal", "Work"])
    XCTAssertEqual(reader.copies.map(\.id), ["extension:reader:20", "extension:reader:30"])
    XCTAssertNil(reader.endTarget)
    XCTAssertEqual(reader.endTargets.map(\.pid), [20, 30])
    XCTAssertEqual(reader.endTargets.map(\.extensionProfile), [.shared, work])
    XCTAssertEqual(grouped[1].endTargets.map(\.pid), [40])
    XCTAssertTrue(grouped[1].copies.isEmpty)
  }
  /// WebKit's processes aren't Dew's children: measured by pid from outside its tree, each once, one already in the census
  /// left as it was and a gone one left out. A WebKit page's web content process is its row's (measured, End process ending
  /// it as that page's), a page it opened sharing it says so, and WebKit's GPU and network processes are rows of their own
  /// that nobody ends.
  func testWebKitsProcessesAreMeasuredFromOutsideDewsTree() throws {
    let me = getpid()
    let census = ProcessCensus(processes: [ProcessCensus.Process(pid: 1, type: "", footprintBytes: 10 << 20)])
      .adding([.init(pid: me, type: "renderer", name: "WebKit page"), .init(pid: me, type: "renderer", name: "WebKit page"),
               .init(pid: 1, type: "renderer", name: "already there"), .init(pid: Int32.max, type: "renderer", name: "gone")])
    XCTAssertEqual(census.processes.map(\.pid), [1, me])
    XCTAssertEqual(census.processes.first?.type, "")
    let web = try XCTUnwrap(census.processes.last)
    XCTAssertEqual(web.type, "renderer")
    XCTAssertGreaterThan(web.footprintBytes, 0)
    XCTAssertGreaterThan(web.startTime, 0)
    XCTAssertEqual(ProcessCensus.startTime(of: me), web.startTime)

    var processes = census.processes
    processes.append(ProcessCensus.Process(pid: 70, type: TaskList.webKitGPU, footprintBytes: 30 << 20))
    processes.append(ProcessCensus.Process(pid: 71, type: TaskList.webKitNetwork, footprintBytes: 20 << 20))
    let opener = UUID(), popup = UUID()
    let list = TaskList.make(census: ProcessCensus(processes: processes), root: 1, cpu: nil,
                             pages: [TaskList.Page(id: opener, title: "Opener", pids: [me], mainPID: me, isShown: true, isPrivate: false),
                                     TaskList.Page(id: popup, title: "Pop-up", pids: [me], mainPID: me, isShown: false, isPrivate: false)],
                             extensions: [])
    let row = try XCTUnwrap(list.row("page:\(opener.uuidString)"))
    XCTAssertTrue(row.measured)
    XCTAssertEqual(row.memoryBytes, web.footprintBytes)
    XCTAssertEqual(row.endTarget, TaskList.EndTarget(pid: me, startTime: web.startTime, pageID: opener))
    XCTAssertEqual(row.sharesProcessWith, 1, "the page it opened is in its process")
    XCTAssertEqual(list.row("process:70")?.label, "WebKit GPU")
    XCTAssertEqual(list.row("process:71")?.label, "Utility: WebKit network")
    XCTAssertNil(list.row("process:70")?.endTarget)
    XCTAssertNil(list.row("process:71")?.endTarget)
  }


  /// What a child's arguments say of it: Chromium's type, an extension's process, its engine id, a service, its name.
  func testAChildsArgumentsSayWhatItIs() {
    let renderer = ProcessCensus.Metadata(arguments: ["/Applications/Dew.app/Contents/Frameworks/Dew Helper (Renderer).app/Contents/MacOS/Dew Helper (Renderer)",
                                                      "--type=renderer", "--extension-process", "--renderer-client-id=12", "--lang=en-US"])
    XCTAssertEqual(renderer, ProcessCensus.Metadata(type: "renderer", isExtension: true, clientID: 12, name: "Dew Helper (Renderer)"))
    let network = ProcessCensus.Metadata(arguments: ["Dew Helper", "--type=utility", "--utility-sub-type=network.mojom.NetworkService"])
    XCTAssertEqual(network.service, "network.mojom.NetworkService")
    XCTAssertNil(network.clientID)
    XCTAssertEqual(TaskList.serviceName(network.service), "Network")
    XCTAssertEqual(TaskList.serviceName("video_capture.mojom.VideoCaptureService"), "Video capture")
    XCTAssertEqual(TaskList.serviceName("media.mojom.CdmServiceBroker"), "Protected video")
    XCTAssertEqual(TaskList.serviceName(""), "Service")
  }

  /// CPU is each process's CPU time over the time between two lists, in percent of one core; nothing on the first, and a
  /// process that started since counts from zero.
  func testCPUIsTheCPUTimeBetweenTwoLists() {
    var cpu = ProcessCPU(nanosPerTick: 1)
    func census(_ ticks: [Int32: UInt64]) -> ProcessCensus {
      ProcessCensus(processes: ticks.map { pid, t in
        var p = ProcessCensus.Process(pid: pid, type: "renderer", footprintBytes: 0)
        p.cpuTicks = t
        return p
      })
    }
    let start = Date(timeIntervalSince1970: 1_000)
    XCTAssertNil(cpu.rates(census([10: 1_000_000_000]), at: start))
    let rates = cpu.rates(census([10: 1_500_000_000, 11: 2_000_000_000]), at: start.addingTimeInterval(1))
    XCTAssertEqual(rates?[10], 50)
    XCTAssertEqual(rates?[11], 200, "new since: all of its time, two cores busy")
  }

  /// Energy Impact as Activity Monitor works it out: CPU time by QoS at this Mac's weights (time no QoS counted at the
  /// plain CPU weight), wakeups from idle and disk bytes at theirs, over the time between two lists. No weights, no
  /// Energy Impact.
  func testEnergyImpactWeighsCPUByQoSWakeupsAndDisk() {
    let k = EnergyCoefficients(cpuTime: 1, cpuWakeup: 0.0002, qosDefault: 1, qosBackground: 0.5, qosUtility: 1, qosLegacy: 1,
                               qosUserInitiated: 1, qosUserInteractive: 1, diskRead: 0, diskWritten: 1e-9)
    var energy = ProcessEnergy(coefficients: k, nanosPerTick: 1)
    var p = ProcessCensus.Process(pid: 10, type: "renderer", footprintBytes: 0)
    let start = Date(timeIntervalSince1970: 1_000)
    XCTAssertNil(energy.rates(ProcessCensus(processes: [p]), at: start))
    p.cpuTicks = 1_000_000_000            // 1 s of CPU in the 2 s:
    p.cpuByQoS.background = 500_000_000   // half in the background, at half weight (0.25 s)
    p.cpuByQoS.default = 400_000_000      // 0.4 s at the default QoS, and 0.1 s at none
    p.idleWakeups = 1_000                 // 0.2 s
    p.diskWrittenBytes = 100_000_000      // 0.1 s
    XCTAssertEqual(energy.rates(ProcessCensus(processes: [p]), at: start.addingTimeInterval(2))?[10], 52.5)
    var none = ProcessEnergy(coefficients: nil, nanosPerTick: 1)
    _ = none.rates(ProcessCensus(processes: [p]), at: start)
    XCTAssertNil(none.rates(ProcessCensus(processes: [p]), at: start.addingTimeInterval(2)), "a Mac without weights")
  }

  /// The weights: the board's own file, else default.plist; a file without `energy_constants` gives none.
  func testEnergyWeightsAreTheBoardsElseTheDefault() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pmenergy-\(UUID())")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    func write(_ name: String, _ plist: [String: Any]) throws {
      try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: dir.appendingPathComponent(name))
    }
    try write("Mac-A.plist", ["energy_constants": ["kcpu_wakeups": 0.0002, "kqos_default": 1.0]])
    try write("default.plist", ["energy_constants": ["kcpu_wakeups": 0.0003]])
    try write("Mac-B.plist", ["other": 1])
    XCTAssertEqual(EnergyCoefficients.load(from: dir, boardID: "Mac-A")?.qosDefault, 1)
    XCTAssertEqual(EnergyCoefficients.load(from: dir, boardID: "Mac-A")?.cpuWakeup, 0.0002)
    XCTAssertEqual(EnergyCoefficients.load(from: dir, boardID: "Mac-C")?.cpuWakeup, 0.0003, "no file of its own")
    XCTAssertEqual(EnergyCoefficients.load(from: dir, boardID: "Mac-B")?.cpuWakeup, 0.0003, "its file has no weights")
    XCTAssertEqual(EnergyCoefficients.load(from: dir, boardID: nil)?.qosDefault, 0, "a weight not given counts nothing")
  }

  func testMemoryIsInActivityMonitorsUnits() {
    XCTAssertEqual(TaskList.memoryText(302 << 20), "302 MB")
    XCTAssertEqual(TaskList.memoryText(UInt64(2.4 * 1_073_741_824)), "2.4 GB")
    XCTAssertEqual(TaskList.memoryText(5 << 19), "2.5 MB")
    XCTAssertEqual(TaskList.cpuText(nil), "–")
  }
}
