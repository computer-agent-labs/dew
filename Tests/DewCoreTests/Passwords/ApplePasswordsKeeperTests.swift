import Darwin
import Security
import XCTest
@testable import DewCore

/// Apple Passwords staying connected after Dew quits (`ApplePasswordsKeeper`): Dew hands the helper and the pairing to a
/// keeper, a Dew opened later goes on with them with no code, the keeper takes the pairing only from Dew and answers
/// only Dew, checked as each runs, and it ends, taking the helper with it, when it's told to, when it's told not to stay
/// and Dew quits, when the helper stops answering, when a Dew that speaks another version asks, and when another keeper
/// takes its socket. Dew, for its part, says nothing to a keeper that isn't Dew. The keeper runs
/// in this process here, on a real socket, in front of the fake helper that does Apple's side.
final class ApplePasswordsKeeperTests: XCTestCase {
  private var keeping: TestKeeping!
  private var folder: String!

  override func setUp() {
    folder = NSTemporaryDirectory() + "kp-\(UUID().uuidString.prefix(8))"
    keeping = TestKeeping(socketPath: folder + "/keeper")
  }

  override func tearDown() {
    keeping.endAll()
    try? FileManager.default.removeItem(atPath: folder)
  }

  /// Dew and its keeper take each other only for themselves: the keeper (its own executable, signed as Dew's identifier
  /// and `.passwords`) takes the Dew it serves, the same app from the same team (a new build of it too, after an update),
  /// or with no team (ad hoc) the very code that started it. Dew takes its own keeper, with no team the very code of the
  /// keeper in its bundle. Where a side is signed with Developer ID (a release), the other has to be too: the team's
  /// Apple Development certificates can sign anything with any identifier. Anything unsigned, another team's, another
  /// app's or a test copy's is refused, and so is a Dew where a keeper should be and a keeper calling a keeper.
  func testTheKeeperAndDewTakeEachOtherOnlyForDew() throws {
    let dew = ApplePasswordsKeeperSigning(identifier: "com.dewbrowser.macos", teamID: "TEAM1", cdhash: Data([1]),
                                          developerID: true)
    let devSigned = ApplePasswordsKeeperSigning(identifier: "com.dewbrowser.macos", teamID: "TEAM1", cdhash: Data([3]))
    let adHoc = ApplePasswordsKeeperSigning(identifier: "com.dewbrowser.macos", teamID: nil, cdhash: Data([1]))
    let rows: [(keeper: ApplePasswordsKeeperSigning, caller: ApplePasswordsKeeperSigning, answered: Bool, why: String)] = [
      (dew, dew, true, "Dew itself"),
      (dew, .init(identifier: "com.dewbrowser.macos", teamID: "TEAM1", cdhash: Data([2]), developerID: true), true,
       "Dew updated"),
      (dew, devSigned, false, "Dew's name and team, signed with the team's Apple Development certificate"),
      (devSigned, .init(identifier: "com.dewbrowser.macos", teamID: "TEAM1", cdhash: Data([4])), true,
       "between two builds signed with Apple Development, the team is enough"),
      (devSigned, dew, true, "Developer ID is asked for only where this side has it"),
      (dew, .init(identifier: nil, teamID: nil, cdhash: nil), false, "unsigned"),
      (dew, .init(identifier: "com.dewbrowser.macos", teamID: "OTHER", cdhash: Data([1]), developerID: true), false,
       "another team, signed as Dew"),
      (dew, .init(identifier: "com.dewbrowser.macos", teamID: nil, cdhash: Data([1])), false, "no team, same code"),
      (dew, .init(identifier: "com.example.app", teamID: "TEAM1", cdhash: Data([1])), false, "another app of the team"),
      (adHoc, adHoc, true, "an ad hoc build, the same code"),
      (adHoc, .init(identifier: "com.dewbrowser.macos", teamID: nil, cdhash: Data([2])), false, "ad hoc, other code"),
      (adHoc, .init(identifier: "com.dewbrowser.macos", teamID: nil, cdhash: nil), false, "ad hoc, no code hash"),
      (.init(identifier: nil, teamID: nil, cdhash: nil), dew, false, "with no signature of its own, it takes no one"),
    ]
    for row in rows { XCTAssertEqual(row.keeper.accepts(row.caller), row.answered, row.why) }

    // The keeper's own signature, and the arguments Dew starts it with (its code hash).
    let keeper = ApplePasswordsKeeperSigning(identifier: "com.dewbrowser.macos.passwords", teamID: "TEAM1", cdhash: Data([9]),
                                             developerID: true)
    let devKeeper = ApplePasswordsKeeperSigning(identifier: "com.dewbrowser.macos.passwords", teamID: "TEAM1", cdhash: Data([7]))
    let adHocKeeper = ApplePasswordsKeeperSigning(identifier: "com.dewbrowser.macos.passwords", teamID: nil, cdhash: Data([9]))
    let started = { (hash: String) in ["/A/Dew.app/Contents/Helpers/Dew Passwords", "--ap-keeper", "/s", hash] }
    let served = try XCTUnwrap(ApplePasswordsKeeperProcess.dewServed(by: keeper, arguments: started("01")))
    let devServed = try XCTUnwrap(ApplePasswordsKeeperProcess.dewServed(by: devKeeper, arguments: started("03")))
    let adHocServed = try XCTUnwrap(ApplePasswordsKeeperProcess.dewServed(by: adHocKeeper, arguments: started("01")))
    let devCopy = ApplePasswordsKeeperSigning(identifier: "com.dewbrowser.macos.dev", teamID: "TEAM1", cdhash: Data([1]),
                                              developerID: true)
    let pairs: [(taker: ApplePasswordsKeeperSigning, other: ApplePasswordsKeeperSigning, taken: Bool, why: String)] = [
      (served, dew, true, "the keeper takes its Dew"),
      (served, .init(identifier: "com.dewbrowser.macos", teamID: "TEAM1", cdhash: Data([2]), developerID: true), true,
       "and its Dew updated"),
      (served, devSigned, false,
       "a release's keeper: a build of Dew's name and team signed with Apple Development hands it no pairing"),
      (devServed, devSigned, true, "a keeper signed with Apple Development takes its Dew signed the same way"),
      (served, keeper, false, "a keeper calling a keeper"),
      (served, devCopy, false, "a test copy calling the person's Dew's keeper"),
      (served, .init(identifier: "com.dewbrowser.macos", teamID: "OTHER", cdhash: Data([1]), developerID: true), false,
       "another team, signed as Dew"),
      (adHocServed, adHoc, true, "ad hoc: the very Dew that started it"),
      (adHocServed, .init(identifier: "com.dewbrowser.macos", teamID: nil, cdhash: Data([2])), false, "ad hoc: another build"),
      (dew.keeper(cdhash: nil), keeper, true, "Dew takes its keeper"),
      (dew.keeper(cdhash: nil), devKeeper, false,
       "a release: a program signed as its keeper with the team's Apple Development certificate gets no hello"),
      (devSigned.keeper(cdhash: nil), devKeeper, true, "a build signed with Apple Development takes its keeper"),
      (dew.keeper(cdhash: nil), dew, false, "a Dew where its keeper should be"),
      (dew.keeper(cdhash: nil), .init(identifier: "com.dewbrowser.macos.dev.passwords", teamID: "TEAM1", cdhash: Data([9]),
                                      developerID: true), false, "a test copy's keeper"),
      (devCopy.keeper(cdhash: nil), keeper, false, "the person's Dew's keeper, for a test copy"),
      (dew.keeper(cdhash: nil), .init(identifier: "com.dewbrowser.macos.passwords", teamID: "OTHER", cdhash: Data([9]),
                                      developerID: true), false, "another team, signed as the keeper"),
      (adHoc.keeper(cdhash: Data([9])), adHocKeeper, true, "ad hoc: the very keeper in its bundle"),
      (adHoc.keeper(cdhash: Data([9])), .init(identifier: "com.dewbrowser.macos.passwords", teamID: nil, cdhash: Data([8])),
       false, "ad hoc: another keeper's code"),
    ]
    for pair in pairs { XCTAssertEqual(pair.taker.accepts(pair.other), pair.taken, pair.why) }
    XCTAssertNil(ApplePasswordsKeeperProcess.dewServed(by: dew, arguments: started("01")),
                 "signed as Dew rather than as a keeper: it serves no Dew")
    XCTAssertNil(ApplePasswordsKeeperProcess.dewServed(by: keeper, arguments: ["Dew Passwords"]), "not started as a keeper")
    XCTAssertNil(ApplePasswordsKeeperProcess.dewServed(by: nil, arguments: started("01")), "unsigned: it serves no Dew")
  }

  /// Over a real socket, with macOS's own check of the caller: a process signed as something else (Apple's `nc`) gets
  /// nothing, and this process, the code the keeper takes here (the test runner plays both), gets the pairing.
  func testARealCallerIsCheckedBySignature() async throws {
    let own = try XCTUnwrap(ApplePasswordsKeeperSigning.own(), "the test runner is signed")
    keeping.accepts = { ApplePasswordsKeeperSigning.peer(of: $0, isSignedAs: own) }
    let helper = FakeAppleHelper(code: "135790", group: FakeAppleHelper.fastGroup)
    let store = ApplePasswordsStore(transport: helper, keeping: keeping, srpGroup: FakeAppleHelper.fastGroup)
    try await pair(store, helper: helper, code: "135790")

    let nc = Process()
    nc.executableURL = URL(fileURLWithPath: "/usr/bin/nc")
    nc.arguments = ["-U", keeping.socketPath]
    let input = Pipe(), output = Pipe()
    // The keeper may close the line before the hello is written, which ends `nc` first: the write then fails, quietly
    // (a line closed before the hello is a refusal too), rather than ending this process with SIGPIPE.
    _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
    nc.standardInput = input
    nc.standardOutput = output
    try nc.run()
    var hello = try JSONSerialization.data(withJSONObject: ["op": "hello", "v": ApplePasswordsKeeperWire.version])
    hello = withUnsafeBytes(of: UInt32(hello.count).littleEndian) { Data($0) } + hello
    try? input.fileHandleForWriting.write(contentsOf: hello)
    // The keeper closes a refused line at once, which ends `nc`; one that answered instead leaves it open, so it's ended
    // after a while and what it heard read.
    DispatchQueue.global().asyncAfter(deadline: .now() + 5) { if nc.isRunning { nc.terminate() } }
    let answer = output.fileHandleForReading.readDataToEndOfFile()
    nc.waitUntilExit()
    XCTAssertTrue(answer.isEmpty, "another program gets no pairing: the keeper closes its line")

    let link = try XCTUnwrap(keeping.attach(stay: true))
    XCTAssertEqual(link.session.key, helper.sessionKey, "Dew itself gets the pairing")
    link.close()
  }

  /// Only the Dew a keeper serves hands it a pairing. A keeper started by another program (here Apple's `nc`, on a line
  /// of its own: as it would start `Dew Passwords`) takes none from it and ends without listening, so no pairing that
  /// program chose sits where Dew's keeper would, for a Dew to take and talk through. Here the test runner is the Dew.
  func testAKeeperTakesAPairingOnlyFromDew() throws {
    XCTAssertEqual(mkdir(folder, 0o700), 0)
    let path = folder + "/handover"
    let server = socket(AF_UNIX, SOCK_STREAM, 0)
    defer { close(server) }
    var address = try XCTUnwrap(ApplePasswordsKeeperWire.address(path))
    let bound = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(server, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    XCTAssertEqual(bound, 0)
    XCTAssertEqual(Darwin.listen(server, 1), 0)
    let nc = Process()
    nc.executableURL = URL(fileURLWithPath: "/usr/bin/nc")
    nc.arguments = ["-U", path]
    let input = Pipe()
    nc.standardInput = input
    nc.standardOutput = FileHandle.nullDevice
    try nc.run()
    addTeardownBlock { if nc.isRunning { nc.terminate() } }
    var handover = try JSONSerialization.data(withJSONObject: [
      "op": "handover", "v": ApplePasswordsKeeperWire.version, "tid": "chosen", "key": Data(count: 16).base64EncodedString(),
      "stay": true,
    ])
    handover = withUnsafeBytes(of: UInt32(handover.count).littleEndian) { Data($0) } + handover
    input.fileHandleForWriting.write(handover)
    var waiting = pollfd(fd: server, events: Int16(POLLIN), revents: 0)
    XCTAssertEqual(poll(&waiting, 1, 10_000), 1, "nc connects")
    let line = accept(server, nil, nil)
    XCTAssertGreaterThanOrEqual(line, 0)

    let ended = expectation(description: "the keeper ended")
    let keeper = ApplePasswordsKeeper(helper: FakeAppleHelper(code: "1"), socketPath: keeping.socketPath,
                                      accepts: { ApplePasswordsKeeperSigning.peer(of: $0, isSignedAs: .own()) },
                                      onEnd: { ended.fulfill() })
    addTeardownBlock { keeper.end() }
    keeper.start(handOver: line)
    wait(for: [ended], timeout: 10)
    XCTAssertFalse(FileManager.default.fileExists(atPath: keeping.socketPath), "it never listened")
  }

  /// A keeper is checked as it runs, not by its file: after an update replaces the file with another build, a keeper
  /// still running the build that was there is still that build, and Dew can still reach it (to go on with its pairing,
  /// or to end it). Here a copy of Apple's `nc`, signed ad hoc, stands in, and its file is swapped for another build.
  /// Each build's hash is read as macOS runs it: `nc` has more than one slice this Mac can run (arm64e and arm64e.x1 on
  /// macOS 27), and the one read from a file needn't be the one that runs.
  func testAKeeperIsCheckedAsItRunsAfterItsFileIsReplaced() throws {
    XCTAssertEqual(mkdir(folder, 0o700), 0)
    let tool = folder + "/keeper-tool"
    let next = folder + "/keeper-tool-next"
    try sign(copyOf: "/usr/bin/nc", to: tool, as: "dew.test.keeper", options: [])
    try sign(copyOf: "/usr/bin/nc", to: next, as: "dew.test.keeper", options: ["-o", "runtime"])
    let nextPath = folder + "/next.sock"
    let nextIn = try listen(at: nextPath, executable: next)
    let nextLine = try XCTUnwrap(ApplePasswordsKeeperWire.connect(nextPath))
    let replaced = try XCTUnwrap(runningCDHash(of: nextLine))
    close(nextLine)
    _ = nextIn()

    let standIn = try listen(at: keeping.socketPath, executable: tool)
    defer { _ = standIn() }
    let line = try XCTUnwrap(ApplePasswordsKeeperWire.connect(keeping.socketPath))
    defer { close(line) }
    let built = try XCTUnwrap(runningCDHash(of: line))
    XCTAssertNotEqual(built, replaced, "two builds")
    let running = ApplePasswordsKeeperSigning(identifier: "dew.test.keeper", teamID: nil, cdhash: built)
    let onDisk = ApplePasswordsKeeperSigning(identifier: "dew.test.keeper", teamID: nil, cdhash: replaced)
    XCTAssertTrue(ApplePasswordsKeeperSigning.peer(of: line, isSignedAs: running))
    XCTAssertFalse(ApplePasswordsKeeperSigning.peer(of: line, isSignedAs: onDisk))

    XCTAssertEqual(rename(next, tool), 0, "the update")
    XCTAssertTrue(ApplePasswordsKeeperSigning.peer(of: line, isSignedAs: running), "still the build it runs")
    XCTAssertFalse(ApplePasswordsKeeperSigning.peer(of: line, isSignedAs: onDisk), "not the one now on disk")
    XCTAssertFalse(ApplePasswordsKeeperSigning.peer(of: line, isSignedAs: .init(identifier: "dew.test.other", teamID: nil,
                                                                                    cdhash: built)), "another app")
  }

  /// A keeper whose socket another keeper took ends, and the helper with it: a Dew that couldn't take it for its own
  /// paired anew and put its keeper there, so this one can't be reached again.
  func testAKeeperWhoseSocketIsTakenEnds() async throws {
    let helper = FakeAppleHelper(code: "918273", group: FakeAppleHelper.fastGroup)
    let store = ApplePasswordsStore(transport: helper, keeping: keeping, srpGroup: FakeAppleHelper.fastGroup)
    try await pair(store, helper: helper, code: "918273")
    let ended = keeping.expectEnd(self)
    XCTAssertEqual(unlink(keeping.socketPath), 0)
    let other = try listen(at: keeping.socketPath)
    defer { _ = other() }
    await fulfillment(of: [ended], timeout: 10)
    XCTAssertTrue(FileManager.default.fileExists(atPath: keeping.socketPath), "the other keeper's socket stays")
  }

  /// Something other than Dew listening where Dew's keeper would (here Apple's `nc`, a program of another team) gets
  /// nothing from Dew: not a hello, so not which sites the person signs in to, and Dew takes no logins from it. Dew pairs
  /// anew instead. A socket in a folder others can open is not used at all.
  func testDewRefusesAKeeperThatIsntDew() async throws {
    XCTAssertEqual(mkdir(folder, 0o700), 0)
    let standIn = try listen(at: keeping.socketPath)
    let store = ApplePasswordsStore(transport: FakeAppleHelper(code: "246802"), keeping: keeping)
    let attached = await store.attachToKeeper()
    XCTAssertFalse(attached, "Dew didn't take it for its keeper")
    XCTAssertEqual(store.state, .notConnected, "Dew asks for a code instead")
    XCTAssertTrue(standIn().isEmpty, "Dew said nothing to it")

    XCTAssertEqual(chmod(folder, 0o755), 0)
    unlink(keeping.socketPath)
    let opened = try listen(at: keeping.socketPath)
    XCTAssertNil(ApplePasswordsKeeperLink.attach(socketPath: keeping.socketPath, stay: true, trusts: { _ in true }),
                 "a keeper's folder others can open isn't used, whoever answers there")
    XCTAssertTrue(opened().isEmpty, "Dew said nothing there")
  }

  /// Apple's `nc` (or `executable`, a copy of it) listening at `path` for one line; the returned call ends it and gives
  /// what it heard.
  private func listen(at path: String, executable: String = "/usr/bin/nc") throws -> () -> Data {
    let nc = Process()
    nc.executableURL = URL(fileURLWithPath: executable)
    nc.arguments = ["-l", "-U", path]
    let heard = Pipe()
    nc.standardOutput = heard
    try nc.run()
    addTeardownBlock { if nc.isRunning { nc.terminate() } }
    for _ in 0..<200 where !FileManager.default.fileExists(atPath: path) { usleep(10_000) }
    XCTAssertTrue(FileManager.default.fileExists(atPath: path), "nc listens")
    return {
      if nc.isRunning { nc.terminate() }
      // Not `waitUntilExit()`: it hears of the exit on the run loop of the thread that started `nc`, and a test that
      // awaits in between can go on on another thread, where it waits forever. `nc` holds the pipe's only write end, so
      // its exit ends the read; the read gets a bound all the same.
      let read = HeardData()
      let done = DispatchSemaphore(value: 0)
      DispatchQueue.global().async {
        read.data = heard.fileHandleForReading.readDataToEndOfFile()
        done.signal()
      }
      guard done.wait(timeout: .now() + 10) == .success else {
        kill(nc.processIdentifier, SIGKILL)
        XCTFail("nc didn't end")
        return Data()
      }
      return read.data
    }
  }

  /// Paired with "Stay connected" on, the helper and the pairing go to a keeper and Dew asks through it. Dew quits; the
  /// Dew opened next finds the keeper and fills with the same pairing: no code, and the same helper answering.
  func testARelaunchedDewUsesTheKeptPairing() async throws {
    let helper = FakeAppleHelper(code: "246813", logins: ["github.com": [["USR": "octo", "PWD": "hunter2"]]], group: FakeAppleHelper.fastGroup)
    let first = ApplePasswordsStore(transport: helper, keeping: keeping, srpGroup: FakeAppleHelper.fastGroup)
    try await pair(first, helper: helper, code: "246813")
    XCTAssertEqual(keeping.keepers, 1, "the pairing went to a keeper")
    let loaded = await first.loadLogins(forHost: "github.com")
    XCTAssertTrue(loaded, "Dew asks through it")
    keeping.quitDew()

    let relaunched = ApplePasswordsStore(transport: FakeAppleHelper(code: "000000"), keeping: keeping)
    XCTAssertEqual(relaunched.state, .notConnected)
    let attached = await relaunched.attachToKeeper()
    XCTAssertTrue(attached)
    XCTAssertEqual(relaunched.state, .connected, "connected with no code")
    XCTAssertEqual(helper.offers, 1, "no new code was asked for")
    let asked = helper.requests
    let reloaded = await relaunched.loadLogins(forHost: "github.com")
    XCTAssertTrue(reloaded)
    XCTAssertEqual(try relaunched.credentials().map(\.username), ["octo"])
    XCTAssertEqual(helper.requests, asked + 1, "the kept helper answered")
    await relaunched.loadPassword(host: "github.com", username: "octo")
    XCTAssertEqual(try relaunched.password(host: "github.com", username: "octo"), "hunter2")
  }

  /// "Stay connected" off: the keeper holding the pairing ends when Dew quits, and the next Dew finds none. Off at
  /// pairing, Dew keeps the helper itself.
  func testTheSwitchOffEndsTheKeeperWhenDewQuits() async throws {
    let helper = FakeAppleHelper(code: "112233", group: FakeAppleHelper.fastGroup)
    let store = ApplePasswordsStore(transport: helper, keeping: keeping, srpGroup: FakeAppleHelper.fastGroup)
    try await pair(store, helper: helper, code: "112233")
    store.stayConnected = false
    XCTAssertEqual(store.state, .connected, "the pairing in use works until Dew quits")
    let ended = keeping.expectEnd(self)
    keeping.quitDew()
    await fulfillment(of: [ended], timeout: 10)
    XCTAssertFalse(FileManager.default.fileExists(atPath: keeping.socketPath), "its socket went with it")
    let next = await ApplePasswordsStore(transport: FakeAppleHelper(code: "1", group: FakeAppleHelper.fastGroup), keeping: keeping, srpGroup: FakeAppleHelper.fastGroup).attachToKeeper()
    XCTAssertFalse(next, "nothing kept")

    let offHelper = FakeAppleHelper(code: "445566", group: FakeAppleHelper.fastGroup)
    let off = ApplePasswordsStore(transport: offHelper, keeping: keeping, srpGroup: FakeAppleHelper.fastGroup)
    off.stayConnected = false
    try await pair(off, helper: offHelper, code: "445566")
    XCTAssertEqual(keeping.keepers, 1, "no keeper for a pairing made with the switch off")
    XCTAssertEqual(off.state, .connected)
  }

  /// Another password manager chosen (or Disconnect): the keeper ends, and the helper with it.
  func testChoosingAnotherPasswordManagerEndsTheKeeper() async throws {
    let helper = FakeAppleHelper(code: "778899", group: FakeAppleHelper.fastGroup)
    let store = ApplePasswordsStore(transport: helper, keeping: keeping, srpGroup: FakeAppleHelper.fastGroup)
    try await pair(store, helper: helper, code: "778899")
    let ended = keeping.expectEnd(self)
    store.quitHelper()
    await fulfillment(of: [ended], timeout: 10)
    XCTAssertEqual(store.state, .notConnected)
    let next = await ApplePasswordsStore(transport: FakeAppleHelper(code: "1"), keeping: keeping).attachToKeeper()
    XCTAssertFalse(next)
  }

  /// A helper that stops answering ends the keeper rather than leaving it to guess: Dew pairs again.
  func testAKeeperWhoseHelperStopsAnsweringEnds() async throws {
    let helper = FakeAppleHelper(code: "102938", logins: ["a.com": [["USR": "u", "PWD": "p"]]], group: FakeAppleHelper.fastGroup)
    let breakable = BreakableHelper(helper)
    let store = ApplePasswordsStore(transport: breakable, keeping: keeping, srpGroup: FakeAppleHelper.fastGroup)
    try await pair(store, helper: helper, code: "102938")
    let ended = keeping.expectEnd(self)
    breakable.broken = true
    _ = await store.loadLogins(forHost: "a.com")
    await fulfillment(of: [ended], timeout: 10)
    XCTAssertEqual(store.state, .notConnected, "paired again, never guessed")
  }

  /// A Dew that speaks another version of the exchange (an update changed it) ends the keeper and pairs anew.
  func testAnotherVersionEndsTheKeeper() async throws {
    let helper = FakeAppleHelper(code: "564738", group: FakeAppleHelper.fastGroup)
    let store = ApplePasswordsStore(transport: helper, keeping: keeping, srpGroup: FakeAppleHelper.fastGroup)
    try await pair(store, helper: helper, code: "564738")
    let ended = keeping.expectEnd(self)
    let line = try XCTUnwrap(ApplePasswordsKeeperWire.connect(keeping.socketPath))
    defer { close(line) }
    XCTAssertTrue(ApplePasswordsKeeperWire.write(["op": "hello", "v": ApplePasswordsKeeperWire.version + 1], to: line))
    let reply = ApplePasswordsKeeperWire.read(line)
    XCTAssertEqual(reply?["refused"] as? String, "version")
    XCTAssertNil(reply?["key"], "no pairing for it")
    await fulfillment(of: [ended], timeout: 10)
  }

  /// A copy of the program at `source`, at `path`, signed ad hoc as `identifier`.
  private func sign(copyOf source: String, to path: String, as identifier: String, options: [String]) throws {
    try FileManager.default.copyItem(atPath: source, toPath: path)
    let codesign = Process()
    codesign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
    codesign.arguments = ["-f", "-s", "-", "-i", identifier] + options + [path]
    codesign.standardOutput = FileHandle.nullDevice
    codesign.standardError = FileHandle.nullDevice
    try codesign.run()
    codesign.waitUntilExit()
    XCTAssertEqual(codesign.terminationStatus, 0, "signed \(path)")
  }

  /// The code hash of the process at the other end of `fd`, of the slice macOS runs, read while its file is unchanged.
  private func runningCDHash(of fd: Int32) -> Data? {
    var token = audit_token_t()
    var size = socklen_t(MemoryLayout<audit_token_t>.size)
    guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &size) == 0 else { return nil }
    let attributes = [kSecGuestAttributeAudit: withUnsafeBytes(of: token) { Data($0) }] as CFDictionary
    var code: SecCode?
    var file: SecStaticCode?
    var info: CFDictionary?
    let flags = SecCSFlags(rawValue: kSecCSSigningInformation | kSecCSDynamicInformation)
    guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code,
          SecCodeCopyStaticCode(code, [], &file) == errSecSuccess, let file,
          SecCodeCopySigningInformation(file, flags, &info) == errSecSuccess else { return nil }
    return (info as? [String: Any])?[kSecCodeInfoUnique as String] as? Data
  }

  private func pair(_ store: ApplePasswordsStore, helper: FakeAppleHelper, code: String) async throws {
    try await store.client.requestCode()
    await store.connected(try await store.client.verify(code: code))
    XCTAssertEqual(store.state, .connected)
  }
}

/// Keepers in this process, as `ApplePasswordsKeeperProcess` starts them as processes of their own.
/// What a stand-in heard, read off the test's thread (`listen(at:)`).
private final class HeardData: @unchecked Sendable {
  var data = Data()
}

private final class TestKeeping: ApplePasswordsKeeping, @unchecked Sendable {
  let socketPath: String
  var accepts: @Sendable (Int32) -> Bool = { _ in true }
  private let lock = NSLock()
  private var started: [ApplePasswordsKeeper] = []
  private var links: [ApplePasswordsKeeperLink] = []
  private var ended: XCTestExpectation?

  init(socketPath: String) { self.socketPath = socketPath }

  var keepers: Int { lock.withLock { started.count } }

  /// As Dew attaches, with the test runner as the keeper's code: `nc` or any other program there isn't taken.
  func attach(stay: Bool) -> ApplePasswordsKeeperLink? {
    let own = ApplePasswordsKeeperSigning.own()
    let link = ApplePasswordsKeeperLink.attach(socketPath: socketPath, stay: stay,
                                               trusts: { ApplePasswordsKeeperSigning.peer(of: $0, isSignedAs: own) })
    if let link { lock.withLock { links.append(link) } }
    return link
  }

  func handOver(_ transport: any ApplePasswordsTransport, session: ApplePasswordsSession,
                stay: Bool) -> ApplePasswordsKeeperLink? {
    var pair: [Int32] = [-1, -1]
    guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { return nil }
    let keeper = ApplePasswordsKeeper(helper: transport, socketPath: socketPath, accepts: { [weak self] in
      self?.accepts($0) ?? false
    }, onEnd: { [weak self] in
      self?.lock.withLock { self?.ended }?.fulfill()
    })
    keeper.start(handOver: pair[1])
    let link = ApplePasswordsKeeperLink.handOver(pair[0], session: session, stay: stay)
    lock.withLock {
      started.append(keeper)
      if let link { links.append(link) }
    }
    return link
  }

  /// Dew quits: its lines to keepers close.
  func quitDew() {
    lock.withLock { links }.forEach { $0.close() }
  }

  func expectEnd(_ test: XCTestCase) -> XCTestExpectation {
    let expectation = test.expectation(description: "the keeper ended")
    lock.withLock { ended = expectation }
    return expectation
  }

  func endAll() {
    lock.withLock { ended = nil }
    lock.withLock { started }.forEach { $0.end() }
  }
}

/// A helper that stops answering when told to.
private final class BreakableHelper: ApplePasswordsTransport, @unchecked Sendable {
  private let helper: FakeAppleHelper
  var broken = false

  init(_ helper: FakeAppleHelper) { self.helper = helper }

  func send(_ message: Data, replies: Set<Int>) async throws -> Data {
    if broken { throw ApplePasswordsHelperFailure.notAnswering }
    return try await helper.send(message, replies: replies)
  }
}
