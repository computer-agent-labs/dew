import XCTest
@testable import DewCore

/// Quick access's rule and memory: resume the
/// workspace's last panel thread when the person used it less than 8 hours ago, else the list; one related thread
/// needing the person opens on its card, two or more the list; the hub has none.
@MainActor
final class AgentPanelMemoryTests: XCTestCase {
  private var defaults: UserDefaults!
  private var memory: AgentPanelMemory!
  private var trip: Workspace!
  private var home: Workspace!
  private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

  override func setUp() async throws {
    defaults = UserDefaults(suiteName: "agent-panel-memory-\(UUID())")!
    memory = AgentPanelMemory(defaults: defaults, accountID: { "account-a" })
    trip = Workspace(title: "Trip")
    home = Workspace(title: "Home")
  }

  /// A thread started from `workspace`'s panel (or `surface`).
  private func thread(_ workspace: Workspace?, _ state: AgentThread.State = .idle, surface: AgentThread.Surface = .panel,
                      message minutes: Double? = nil, archived: Bool = false) -> AgentThread {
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
    XCTAssertEqual(memory.pointer(for: trip.id), AgentPanelPointer(threadID: a.id, lastHumanUseAt: t0))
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
    XCTAssertNil(memory.pointer(for: trip.id), "unreadable")
    XCTAssertEqual(decide(trip, [a], at: t0), .list)
    defaults.set([trip.id.uuidString: ["thread": "not-an-id", "at": t0.timeIntervalSinceReferenceDate] as [String: Any]], forKey: key)
    XCTAssertNil(memory.pointer(for: trip.id), "no thread id")
  }

  /// ← clears the pointer: the next entry shows the list.
  func testBackClearsThePointer() {
    let a = thread(trip)
    memory.noteUse(of: a.id, in: trip.id, at: t0)
    memory.clear(workspace: trip.id)
    XCTAssertNil(memory.pointer(for: trip.id))
    XCTAssertEqual(decide(trip, [a], at: t0.addingTimeInterval(60)), .list)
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

  /// One related thread waiting: its card, over a recent pointer to another. Two or more: the list.
  func testOneVersusSeveralNeedYou() {
    let a = thread(trip), waits = thread(trip, .needsYou), also = thread(trip, .needsYou)
    memory.noteUse(of: a.id, in: trip.id, at: t0)
    let soon = t0.addingTimeInterval(60)
    XCTAssertEqual(decide(trip, [a, waits], at: soon), .thread(waits.id), "one waiting: its card, over the recent chat")
    XCTAssertEqual(decide(trip, [a, waits, also], at: soon), .list, "two waiting: the list, waiting ones first")
    XCTAssertEqual(decide(trip, [a, waits], at: t0.addingTimeInterval(86400)), .thread(waits.id), "whatever the pointer's age")
  }

  /// Another workspace's request, a hub thread's or an archived one's never opens this panel.
  func testUnrelatedNeedsYouIsIgnored() {
    let a = thread(trip)
    memory.noteUse(of: a.id, in: trip.id, at: t0)
    let elsewhere = thread(home, .needsYou)
    let hub = thread(nil, .needsYou, surface: .hub)
    var archived = thread(trip, .needsYou)
    archived.archivedAt = t0
    let soon = t0.addingTimeInterval(60)
    XCTAssertEqual(decide(trip, [a, elsewhere, hub, archived], at: soon), .thread(a.id), "this workspace's own pointer")
    XCTAssertEqual(decide(trip, [elsewhere, hub], at: soon.addingTimeInterval(9 * 3600)), .list)
  }

  // MARK: Threads that go

  /// A pointer to a thread archived, deleted, missing or not this workspace's panel's: the list. Forgetting a thread
  /// clears every pointer to it.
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
    XCTAssertEqual(decide(trip, [hubThread], at: soon), .list, "not one this panel started")
    memory.noteUse(of: a.id, in: trip.id, at: t0)
    memory.noteUse(of: a.id, in: home.id, at: t0)
    memory.forget(thread: a.id)
    XCTAssertNil(memory.pointer(for: trip.id))
    XCTAssertNil(memory.pointer(for: home.id))
  }

  // MARK: Where

  /// The hub has no quick-access panel; no workspace: the list.
  func testHubIsOff() {
    let hub = Workspace(id: Workspace.agentsWorkspaceId, title: "Agents")
    XCTAssertEqual(decide(hub, [thread(nil, .needsYou, surface: .hub)], at: t0), .off)
    XCTAssertEqual(decide(nil, [], at: t0), .list)
  }

  /// Per workspace, per account, shared by every memory on the same defaults (every window of the Mac).
  func testMemoryIsPerWorkspaceAndAccount() {
    let a = thread(trip), b = thread(home)
    memory.noteUse(of: a.id, in: trip.id, at: t0)
    memory.noteUse(of: b.id, in: home.id, at: t0)
    let otherWindow = AgentPanelMemory(defaults: defaults, accountID: { "account-a" })
    XCTAssertEqual(otherWindow.pointer(for: trip.id)?.threadID, a.id, "another window reads the same memory")
    XCTAssertEqual(otherWindow.pointer(for: home.id)?.threadID, b.id)
    let otherAccount = AgentPanelMemory(defaults: defaults, accountID: { "account-b" })
    XCTAssertNil(otherAccount.pointer(for: trip.id), "another account's is its own")
  }

  // MARK: The list

  /// This workspace's panel threads, not archived: Needs you, then Working, then Chats by latest message.
  func testListOrder() {
    let old = thread(trip, message: 1), new = thread(trip, message: 5)
    let busy = thread(trip, .working, message: 0), waits = thread(trip, .needsYou, message: 0)
    let archived = thread(trip, message: 9, archived: true)
    let elsewhere = thread(home, message: 9), hub = thread(nil, surface: .hub, message: 9)
    let listed = AgentPanelMemory.listed([old, archived, new, busy, elsewhere, waits, hub], in: trip.id).map(\.id)
    XCTAssertEqual(listed, [waits.id, busy.id, new.id, old.id])
  }
}
