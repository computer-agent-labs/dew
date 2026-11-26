import XCTest
@testable import DewCore

/// Whose input `AgentInput` says it is while a `dew` command runs: the command's own code and the events it sends are
/// the agent's; the person's events are theirs, even mid-command; a command waiting for the person marks nothing.
@MainActor
final class AgentInputTests: XCTestCase {
  /// Where the command stops, for the test to look from outside it.
  @MainActor final class Gate {
    private var continuation: CheckedContinuation<Void, Never>?
    func wait() async { await withCheckedContinuation { continuation = $0 } }
    func reached() async { while continuation == nil { await Task.yield() } }
    func open() { continuation?.resume(); continuation = nil }
    /// What the command saw, for the test.
    var seen: [Bool] = []
    /// A task that waits here.
    var task: Task<Void, Never>?
  }

  func testOnlyAnAgentsInputWhileDewIsBehindKeepsItsWindowBehind() {
    let rows: [(byAgent: Bool, active: Bool, behind: Bool)] = [
      (true, false, true),    // the agent's click, Dew behind: its window isn't ordered forward
      (false, false, false),  // the person's click raises and activates as always
      (true, true, false),    // Dew in front: nothing to keep behind
    ]
    for row in rows {
      let answer = AgentInput.handling(byAgent: row.byAgent) { AgentInput.keepsWindowBehind(appIsActive: row.active) }
      XCTAssertEqual(answer, row.behind, "\(row)")
    }
  }

  func testTheCommandAndItsEventsAreTheAgentsAndItsWaitForThePersonIsnt() async {
    XCTAssertFalse(AgentInput.isActive)
    let delivering = Gate(), waiting = Gate()
    let command = Task { @MainActor in
      await AgentInput.during {
        XCTAssertTrue(AgentInput.isActive, "the command's own code")
        XCTAssertTrue(AgentInput.handling(byAgent: false) { AgentInput.isActive }, "an event it sends from its code")
        // Its input settling: a click's action may come a beat after its event.
        await delivering.wait()
        await AgentInput.outside {
          waiting.seen.append(AgentInput.isActive)
          await waiting.wait()
        }
        XCTAssertTrue(AgentInput.isActive, "its code again after the wait")
      }
    }

    await delivering.reached()
    XCTAssertTrue(AgentInput.isActive, "while it delivers and settles, what happens beside it is the agent's")
    XCTAssertFalse(AgentInput.handling(byAgent: false) { AgentInput.isActive }, "but the person's own event is theirs")
    XCTAssertTrue(AgentInput.handling(byAgent: true) { AgentInput.isActive }, "and one the command posted is its")
    delivering.open()

    await waiting.reached()
    XCTAssertEqual(waiting.seen, [true], "its own code stays marked while it waits")
    XCTAssertFalse(AgentInput.isActive, "waiting for the person, nothing else is the agent's")
    XCTAssertFalse(AgentInput.handling(byAgent: false) { AgentInput.isActive }, "the person's click goes through")
    XCTAssertTrue(AgentInput.handling(byAgent: true) { AgentInput.isActive }, "an event the command posted still isn't theirs")
    XCTAssertFalse(AgentInput.refuse("x"), "nothing to refuse")
    waiting.open()

    await command.value
    XCTAssertFalse(AgentInput.isActive, "done")
    XCTAssertEqual(AgentInput.depth, 0)
  }

  func testAWaitOutsideACommandAndTwoCommandsAtOnce() async {
    await AgentInput.outside { XCTAssertEqual(AgentInput.depth, 0, "outside a command it changes nothing") }
    let delivering = Gate(), waiting = Gate()
    let first = Task { @MainActor in await AgentInput.during { await AgentInput.outside { await waiting.wait() } } }
    let second = Task { @MainActor in await AgentInput.during { await delivering.wait() } }
    await waiting.reached()
    await delivering.reached()
    XCTAssertTrue(AgentInput.isActive, "one command waits, the other delivers")
    delivering.open()
    await second.value
    XCTAssertFalse(AgentInput.isActive, "only the waiting one is left")
    waiting.open()
    await first.value
    XCTAssertEqual(AgentInput.depth, 0)
  }

  /// A task a command started outlives it (Dew Agent's run after `dew ui key return`): it isn't the command's any more, and
  /// waiting in it doesn't take another command's delivery out of `depth`.
  func testATaskThatOutlivesItsCommandIsntItsOwn() async {
    let leaked = Gate(), delivering = Gate()
    await AgentInput.during {
      leaked.task = Task { @MainActor in
        await leaked.wait()
        XCTAssertFalse(AgentInput.inCommand, "its command ended")
        await AgentInput.outside {
          leaked.seen.append(AgentInput.isActive)
          leaked.seen.append(AgentInput.depth == 1)
        }
      }
    }
    let second = Task { @MainActor in await AgentInput.during { await delivering.wait() } }
    await delivering.reached()
    await leaked.reached()
    leaked.open()
    await leaked.task?.value
    XCTAssertEqual(leaked.seen, [true, true], "the other command still delivers, marked")
    XCTAssertTrue(AgentInput.isActive)
    delivering.open()
    await second.value
    XCTAssertEqual(AgentInput.depth, 0)
  }

  /// A task of the command still waiting when the command ends: `depth` comes out even.
  func testACommandEndingWhileItsTaskWaits() async {
    let waiting = Gate()
    let command = Task { @MainActor in
      await AgentInput.during {
        waiting.task = Task { @MainActor in await AgentInput.outside { await waiting.wait() } }
        await waiting.reached()
        XCTAssertEqual(AgentInput.depth, 0, "waiting")
        // Its other code waiting too: out of `depth` once.
        await AgentInput.outside { XCTAssertEqual(AgentInput.depth, 0) }
        XCTAssertEqual(AgentInput.depth, 0, "still waiting in its task")
      }
    }
    await command.value
    XCTAssertEqual(AgentInput.depth, 0, "ended while its task waits")
    waiting.open()
    await waiting.task?.value
    XCTAssertEqual(AgentInput.depth, 0, "and that task's wait ending puts nothing back")
  }

  func testRefusedOnlyForTheAgent() async {
    AgentInput.refused = nil
    XCTAssertFalse(AgentInput.refuse("Only you can apply a new setup."))
    XCTAssertNil(AgentInput.refused)
    let refused = await AgentInput.during { AgentInput.refuse("Only you can apply a new setup.") }
    XCTAssertTrue(refused)
    XCTAssertEqual(AgentInput.refused, "Only you can apply a new setup.")
    AgentInput.refused = nil
  }
}
