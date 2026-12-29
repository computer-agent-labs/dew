import XCTest
@testable import DewCore

/// Quick access's rule and memory: resume the last chat the person used in any panel when they used it less than 8
/// hours ago, else the list; one listed chat needing the person, from any workspace, opens on its card, two or more the
/// list; the hub has none. A new chat's earlier chats: the idle ones of the last 8 hours, from any workspace.
@MainActor
final class AgentPanelMemoryTests: XCTestCase {
  private var defaults: UserDefaults!
  private var memory: AgentPanelMemory!
  private var trip: Workspace!
  private var home: Workspace!
  private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

  override func setUp() async throws {
    defaults = UserDefaults(suiteName: TestDefaults.name("agent-panel-memory-"))!
    memory = AgentPanelMemory(defaults: defaults, accountID: { "account-a" })
    trip = Workspace(title: "Trip")
    home = Workspace(title: "Home")
  }

  /// A thread started from `workspace`'s panel (or `surface`), asked something `minutes` after t0 (nil: nothing in it).
  private func thread(_ workspace: Workspace?, _ state: AgentThread.State = .idle, surface: AgentThread.Surface = .panel,
                      message minutes: Double? = 0, archived: Bool = false) -> AgentThread {
    var made = AgentThread(sourceWorkspaceID: workspace?.id, sourceProfileID: BrowserProfile.personalID, surface: surface, createdAt: t0)
    made.state = state
    made.lastMessageAt = minutes.map { t0.addingTimeInterval($0 * 60) }
    if archived { made.archivedAt = t0 }
    return made
  }

  private func decide(_ workspace: Workspace?, _ threads: [AgentThread], at now: Date, explicit: UUID? = nil) -> AgentPanelMemory.Decision {
    memory.decide(workspace: workspace, threads: threads, now: now, explicit: explicit)
  }

  // MARK: Resume

  /// Nothing used yet: the list. Once used, its thread.
  func testFirstUse() {
    let a = thread(trip)
    XCTAssertEqual(decide(trip, [a], at: t0), .list, "no pointer: the list")
    memory.noteUse(of: a.id, in: trip.id, at: t0)
    XCTAssertEqual(decide(trip, [a], at: t0.addingTimeInterval(60)), .thread(a.id), "used a minute ago")
    XCTAssertEqual(memory.pointer, AgentPanelPointer(threadID: a.id, lastHumanUseAt: t0))
  }

  /// Less than 8 hours: resumed; at 8:00:00: the list.
  func testEightHourEdge() {
    let a = thread(trip)
    memory.noteUse(of: a.id, in: trip.id, at: t0)
    XCTAssertEqual(decide(trip, [a], at: t0.addingTimeInterval(8 * 3600 - 1)), .thread(a.id), "7:59:59")
    XCTAssertEqual(decide(trip, [a], at: t0.addingTimeInterval(8 * 3600)), .list, "8:00:00")
    XCTAssertEqual(AgentPanelMemory.resumeWindow, 8 * 3600)
  }

  /// Only the person's use moves the pointer: a run that finished or replied (the thread's own times) doesn't make an
  /// old pointer recent.
  func testAgentEventsDontCountAsUse() {
    var a = thread(trip)
    memory.noteUse(of: a.id, in: trip.id, at: t0)
    let later = t0.addingTimeInterval(9 * 3600)
    a.lastMessageAt = later.addingTimeInterval(-60)
    a.lastActivityAt = later.addingTimeInterval(-60)
    a.readAt = later.addingTimeInterval(-60)
    XCTAssertEqual(decide(trip, [a], at: later), .list, "Dew Agent answering a minute ago isn't the person's use")
    memory.noteUse(of: a.id, in: trip.id, at: later.addingTimeInterval(-120))
    XCTAssertEqual(decide(trip, [a], at: later), .thread(a.id), "the person's use is")
  }

  /// A use time after now (a clock set back) or one that can't be read: the list.
  func testFutureOrInvalidTimesShowTheList() {
    let a = thread(trip)
    memory.noteUse(of: a.id, in: trip.id, at: t0.addingTimeInterval(3600))
    XCTAssertEqual(decide(trip, [a], at: t0), .list, "an hour in the future")
    XCTAssertFalse(AgentPanelMemory.isRecent(Date(timeIntervalSinceReferenceDate: .nan), now: t0), "not a time")
    let key = AgentPanelMemory.defaultsKey + ".account-a"
    XCTAssertNotNil(defaults.dictionary(forKey: key), "kept under the account's own key")
    defaults.set([trip.id.uuidString: ["thread": a.id.uuidString, "at": "yesterday"]], forKey: key)
    XCTAssertNil(memory.pointer, "unreadable")
    XCTAssertEqual(decide(trip, [a], at: t0), .list)
    defaults.set([trip.id.uuidString: ["thread": "not-an-id", "at": t0.timeIntervalSinceReferenceDate] as [String: Any]], forKey: key)
    XCTAssertNil(memory.pointer, "no thread id")
  }

  /// ← and + clear the pointer: the next entry, in any workspace, shows the list.
  func testBackClearsThePointer() {
    let a = thread(trip)
    memory.noteUse(of: a.id, in: trip.id, at: t0)
    memory.clear()
    XCTAssertNil(memory.pointer)
    XCTAssertEqual(decide(trip, [a], at: t0.addingTimeInterval(60)), .list)
    XCTAssertEqual(decide(home, [a], at: t0.addingTimeInterval(60)), .list)
  }

  /// A workspace turned private or gone drops a pointer last used there, and only that one.
  func testClearUsedIn() {
    let a = thread(trip)
    memory.noteUse(of: a.id, in: trip.id, at: t0)
    memory.clear(usedIn: home.id)
    XCTAssertEqual(memory.pointer?.threadID, a.id, "used in another workspace: kept")
    memory.clear(usedIn: trip.id)
    XCTAssertNil(memory.pointer)
  }

  /// A click on a thread, flag, notice or notification opens it whatever its age; not one archived or gone.
  func testExplicitTargetBypassesAge() {
    let a = thread(trip), b = thread(trip)
    let archived = thread(trip, archived: true)
    memory.noteUse(of: a.id, in: trip.id, at: t0)
    let days = t0.addingTimeInterval(3 * 86400)
    XCTAssertEqual(decide(trip, [a, b], at: days), .list, "three days on")
    XCTAssertEqual(decide(trip, [a, b], at: days, explicit: b.id), .thread(b.id), "clicked: opened whatever its age")
    XCTAssertEqual(decide(trip, [a, archived], at: days, explicit: archived.id), .list, "archived: the list")
    XCTAssertEqual(decide(trip, [a], at: days, explicit: UUID()), .list, "not here: the list")
    // A thread needing the person elsewhere doesn't take a click's place (explicit clicks open their target).
    let waits = thread(trip, .needsYou)
    XCTAssertEqual(decide(trip, [a, b, waits], at: days, explicit: b.id), .thread(b.id))
  }

  // MARK: Needs you

  /// One listed thread waiting: its card, over a recent pointer to another. Two or more: the list.
  func testOneVersusSeveralNeedYou() {
    let a = thread(trip), waits = thread(trip, .needsYou), also = thread(trip, .needsYou)
    memory.noteUse(of: a.id, in: trip.id, at: t0)
    let soon = t0.addingTimeInterval(60)
    XCTAssertEqual(decide(trip, [a, waits], at: soon), .thread(waits.id), "one waiting: its card, over the recent chat")
    XCTAssertEqual(decide(trip, [a, waits, also], at: soon), .list, "two waiting: the list, waiting ones first")
    XCTAssertEqual(decide(trip, [a, waits], at: t0.addingTimeInterval(86400)), .thread(waits.id), "whatever the pointer's age")
  }

  /// Another workspace's request and a hub chat's open this panel too, a private workspace's included (chats aren't
  /// tied to a workspace); an archived one's or a job worker's never do.
  func testNeedsYouFromAnywhere() {
    let a = thread(trip)
    memory.noteUse(of: a.id, in: trip.id, at: t0)
    let soon = t0.addingTimeInterval(60)
    let elsewhere = thread(home, .needsYou)
    XCTAssertEqual(decide(trip, [a, elsewhere], at: soon), .thread(elsewhere.id), "another workspace's: its card")
    let hub = thread(nil, .needsYou, surface: .hub)
    XCTAssertEqual(decide(trip, [a, hub], at: soon), .thread(hub.id), "a hub chat's: its card")
    XCTAssertEqual(decide(trip, [a, elsewhere, hub], at: soon), .list, "two: the list")
    var archived = thread(trip, .needsYou)
    archived.archivedAt = t0
    var worker = thread(nil, .needsYou, surface: .hub)
    worker.leadID = UUID()
    XCTAssertEqual(decide(trip, [a, archived, worker], at: soon), .thread(a.id), "archived and a worker's: the pointer's chat")
  }

  // MARK: Threads that go

  /// A pointer to a thread archived, deleted or missing: the list. A hub chat or another workspace's resumes. Forgetting
  /// a thread clears the pointer to it.
  func testArchivedDeletedOrMissingThread() {
    let a = thread(trip)
    memory.noteUse(of: a.id, in: trip.id, at: t0)
    let soon = t0.addingTimeInterval(60)
    var archived = a
    archived.archivedAt = soon
    XCTAssertEqual(decide(trip, [archived], at: soon), .list, "archived")
    XCTAssertEqual(decide(trip, [], at: soon), .list, "deleted")
    let hubThread = thread(nil, surface: .hub)
    memory.noteUse(of: hubThread.id, in: trip.id, at: t0)
    XCTAssertEqual(decide(trip, [hubThread], at: soon), .thread(hubThread.id), "a hub chat used in this panel")
    let empty = thread(trip, message: nil)
    memory.noteUse(of: empty.id, in: trip.id, at: t0)
    XCTAssertEqual(decide(trip, [empty], at: soon), .list, "nothing in it: not resumed")
    memory.noteUse(of: a.id, in: trip.id, at: t0)
    memory.forget(thread: a.id)
    XCTAssertNil(memory.pointer)
  }

  // MARK: Where

  /// The hub has no quick-access panel; no workspace: the list.
  func testHubIsOff() {
    let hub = Workspace(id: Workspace.agentsWorkspaceId, title: "Agents")
    XCTAssertEqual(decide(hub, [thread(nil, .needsYou, surface: .hub)], at: t0), .off)
    XCTAssertEqual(decide(nil, [], at: t0), .list)
  }

  /// One pointer for the account, whatever workspace: the chat used in Trip's panel comes back in Home's. Shared by
  /// every memory on the same defaults (every window of the Mac); another account's is its own.
  func testOnePointerAcrossWorkspacesPerAccount() {
    let a = thread(trip), b = thread(home)
    memory.noteUse(of: a.id, in: trip.id, at: t0)
    XCTAssertEqual(decide(home, [a, b], at: t0.addingTimeInterval(60)), .thread(a.id), "Trip's chat, resumed in Home")
    memory.noteUse(of: b.id, in: home.id, at: t0.addingTimeInterval(120))
    XCTAssertEqual(decide(trip, [a, b], at: t0.addingTimeInterval(180)), .thread(b.id), "the last one used, anywhere")
    let otherWindow = AgentPanelMemory(defaults: defaults, accountID: { "account-a" })
    XCTAssertEqual(otherWindow.pointer?.threadID, b.id, "another window reads the same memory")
    let otherAccount = AgentPanelMemory(defaults: defaults, accountID: { "account-b" })
    XCTAssertNil(otherAccount.pointer, "another account's is its own")
  }

  /// Memory saved per workspace before: the newest entry is the pointer.
  func testOlderPerWorkspaceMemoryReadsAsNewest() {
    let a = thread(trip), b = thread(home)
    let at: (Double) -> Double = { self.t0.addingTimeInterval($0).timeIntervalSinceReferenceDate }
    defaults.set([trip.id.uuidString: ["thread": a.id.uuidString, "at": at(0)] as [String: Any],
                  home.id.uuidString: ["thread": b.id.uuidString, "at": at(60)] as [String: Any]],
                 forKey: AgentPanelMemory.defaultsKey + ".account-a")
    XCTAssertEqual(memory.pointer?.threadID, b.id)
    // The pointer archived (or its workspace gone private): nothing resumes, not the older entry in its place.
    memory.forget(thread: b.id)
    XCTAssertNil(memory.pointer, "forgotten: the older entry doesn't take its place")
    defaults.set([trip.id.uuidString: ["thread": a.id.uuidString, "at": at(0)] as [String: Any],
                  home.id.uuidString: ["thread": b.id.uuidString, "at": at(60)] as [String: Any]],
                 forKey: AgentPanelMemory.defaultsKey + ".account-a")
    memory.clear(usedIn: home.id)
    XCTAssertNil(memory.pointer, "its workspace gone: nor here")
    defaults.set([trip.id.uuidString: ["thread": a.id.uuidString, "at": at(0)] as [String: Any],
                  home.id.uuidString: ["thread": b.id.uuidString, "at": at(60)] as [String: Any]],
                 forKey: AgentPanelMemory.defaultsKey + ".account-a")
    memory.forget(thread: a.id)
    XCTAssertEqual(memory.pointer?.threadID, b.id, "an older entry forgotten: the pointer stays")
  }

  // MARK: The list

  /// An earlier chat's time on its row.
  func testAge() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
    let locale = Locale(identifier: "en_US")
    // Thursday 2026-12-10, 15:00 Pacific.
    let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 15))!
    func age(_ seconds: TimeInterval) -> String {
      AgentPanelMemory.age(now.addingTimeInterval(-seconds), now: now, calendar: calendar, locale: locale)
    }
    XCTAssertEqual(age(30), "Now")
    XCTAssertEqual(age(12 * 60), "12m")
    XCTAssertEqual(age(3 * 3600), "3h")
    XCTAssertEqual(age(16 * 3600), "Yesterday", "23:00 the day before")
    XCTAssertEqual(age(2 * 86400), "Tue")
    XCTAssertEqual(age(8 * 86400), "Dec 2")
    XCTAssertEqual(age(-60), "Now", "a time ahead of the clock")
  }

  /// A new chat's earlier chats: every idle one from any workspace or the hub, newest first; not working or needing the
  /// person (they're above), not archived, empty, another Mac's or a job worker's. A private workspace's is listed too.
  func testRecent() {
    let old = thread(trip, message: 1), new = thread(trip, message: 5)
    let elsewhere = thread(home, message: 3), hub = thread(nil, surface: .hub, message: 4)
    let busy = thread(trip, .working, message: 9), waits = thread(trip, .needsYou, message: 9)
    let archived = thread(trip, message: 9, archived: true), empty = thread(trip, message: nil)
    var remote = thread(trip, message: 9)
    remote.isRemote = true
    var worker = thread(nil, surface: .hub, message: 9)
    worker.leadID = UUID()
    let secret = Workspace(title: "Secret")
    secret.isPrivate = true
    let started = thread(secret, message: 2)
    let all = [old, archived, new, busy, elsewhere, waits, hub, empty, remote, worker, started]
    let recent = AgentPanelMemory.recent(all, now: t0.addingTimeInterval(600)).map(\.id)
    XCTAssertEqual(recent, [new.id, hub.id, elsewhere.id, started.id, old.id], "a private workspace's chat listed like any other")
  }

  /// Only chats that moved in the last 8 hours: 7:59:59 ago is in, 8:00:00 isn't; a time ahead of the clock is in. The
  /// list shows five and counts the rest (`recentLimit`), so `recent` gives them all.
  func testRecentWindow() {
    let now = t0.addingTimeInterval(9 * 3600)
    func moved(_ secondsAgo: TimeInterval) -> AgentThread {
      var made = thread(trip, message: nil)
      made.lastMessageAt = now.addingTimeInterval(-secondsAgo)
      return made
    }
    let inside = moved(8 * 3600 - 1), edge = moved(8 * 3600), ahead = moved(-60)
    XCTAssertEqual(AgentPanelMemory.recent([inside, edge, ahead], now: now).map(\.id), [ahead.id, inside.id], "8:00:00 ago is out")
    let six = (1...6).map { moved(TimeInterval($0) * 60) }
    let listed = AgentPanelMemory.recent(six, now: now)
    XCTAssertEqual(listed.map(\.id), six.map(\.id), "all six, newest first")
  }

  /// With no chat of the last hours, the newest three: one Dew archived after an untouched day is listed, one the person
  /// archived isn't.
  func testLatestLeavesOutWhatThePersonArchived() {
    func archived(message: TimeInterval, after: TimeInterval) -> AgentThread {
      var made = thread(trip, message: message)
      made.archivedAt = made.lastTouchedAt.addingTimeInterval(after)
      return made
    }
    let byHand = archived(message: 9, after: 60), byDew = archived(message: 8, after: AgentThread.autoArchiveAge + 1)
    let open = thread(trip, message: 7), older = thread(trip, message: 6), oldest = thread(trip, message: 5)
    XCTAssertEqual(AgentPanelMemory.latest([oldest, byHand, open, byDew, older]).map(\.id), [byDew.id, open.id, older.id])
    XCTAssertEqual(AgentPanelMemory.latest([byHand]), [], "nothing left to list")
    XCTAssertEqual(AgentPanelMemory.all([byHand]).map(\.id), [byHand.id], "still in All chats")
  }
}
