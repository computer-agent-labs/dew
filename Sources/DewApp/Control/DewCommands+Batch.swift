import AppKit
import DewCore

/// `dew batch`: many commands in one request, run in order, each through `handle` as if it had come
/// on its own, so every step gets what a separate call gets (the page it names or the active one at that moment, the
/// shell's folder, the checks every command goes through). The steps are read and checked first (`DewBatch`): nothing
/// runs when any step can't. Then each runs to its end before the next starts. What differs from separate calls:
///
/// - Time. The batch has one limit for all of it (`--timeout`, else a little less than the tool waits), so it always
///   answers with what it did before the tool gives up. A step still going when that runs out is stopped, as one is when
///   the tool leaves, and exit 6 says so. A step's own `--timeout` counts inside that limit: a longer one needs a longer
///   `dew batch --timeout`.
/// - What only the person can answer stops it even with `--keep-going` (`DewBatch.exitsThatStop`): later steps would
///   only ask again or be refused again.
/// - The tool leaving stops it before the next step starts, not only inside one.
/// - The switch. Turning off "Allow agents" stops a batch between steps: closing the socket alone
///   wouldn't, since its request is already in.
/// - A dialog that opens mid-batch is what it is for a separate call: the step it stopped fails and says so, the steps
///   after it on that page are refused at once, and a `dialog accept` step can answer it.
/// - The page. `dew batch --tab <page>` is the page of every step that names none of its own (`DewBatchPage`), so a step
///   never lands on whatever page happens to be in front.
extension DewCommands {
  /// How a step or bounded observation ended.
  enum StepEnd<Value: Sendable>: Sendable {
    case done(Value)
    /// The batch's time ran out first.
    case outOfTime
    /// The tool left (`DewControlServer` cancels the request).
    case cancelled
  }

  /// Outcome of post-batch observation (`postActionJSON` is pre-encoded so it crosses concurrency boundaries cleanly).
  struct BatchObservationResult: Sendable {
    var response: DewResponse
    var postActionJSON: String?
  }

  struct StepResult {
    var number: Int
    var step: DewBatch.Step
    var response: DewResponse
    var seconds: Double
    /// Pre-encoded post-batch observation JSON for the step envelope, regardless of the step's `data` shape.
    var postActionJSON: String? = nil
    var ran: DewBatch.Ran { DewBatch.Ran(number: number, args: step.args, exitCode: response.exitCode) }
  }

  /// A step checked and ready: its words, and whether it has a `--max-chars` of its own, which the batch's then leaves
  /// alone.
  struct PreparedStep {
    var argv: [String]
    var ownMaxChars: Bool
  }

  func batch(_ request: DewRequest, _ args: DewArguments) async -> DewResponse {
    func usage(_ message: String) -> DewResponse { DewResponse(exitCode: 2, stderr: "dew batch: \(message)") }
    guard args.positionals.count == 1, let script = args.positionals.first else {
      return usage(args.positionals.isEmpty ? "no steps: give a file, or pipe them in (dew batch < steps.txt)" : "one file of steps at a time")
    }
    if args[option: DewOutputWindow.offsetOption] != nil { return usage("--offset is for one step, not the whole batch") }
    let batchPage = args[option: "tab"]
    let maxChars: Int?
    let budget: TimeInterval
    let steps: [DewBatch.Step]
    var prepared: [PreparedStep] = []
    do {
      maxChars = try DewOutputWindow(args)?.maxChars
      budget = try timeout(args, default: max(1, (request.timeout ?? 120) - 5))
      steps = try DewBatch.parse(script)
      for (index, step) in steps.enumerated() {
        do {
          prepared.append(try prepare(step.args, maxChars: maxChars, page: batchPage))
        } catch {
          let problem = (error as? Failure)?.message ?? "\(error)"
          return usage("\(DewBatch.place(of: step, index: index + 1)): \(problem); nothing was run")
        }
      }
    } catch let failure as Failure {
      return usage(failure.message)
    } catch let error as DewBatch.ParseError {
      return usage("\(error); nothing was run")
    } catch {
      return usage("\(error)")
    }

    let started = Date()
    let deadline = started.addingTimeInterval(budget)
    let keepGoing = args.has("keep-going")
    var results: [StepResult] = []
    var openedTabs: [Int: String] = [:]
    var stop: (reason: String, code: Int32)?
    for (index, step) in prepared.enumerated() {
      // The tool left: nobody reads the answer, and nothing more may be done for it.
      if Task.isCancelled { return DewResponse(exitCode: 1, stderr: "dew batch: stopped") }
      let argv = step.argv
      if index > 0, !(delegate?.services?.preferences.allowCommandLineControl ?? false) {
        stop = ("\"\(AgentSwitchText.title)\" was turned off in Dew", 4)
        break
      }
      // A copy of the batch's request, so what it carries (the folder, --json, a session) carries over.
      var copy = request
      copy.argv = argv
      copy.timeout = deadline.timeIntervalSinceNow
      let stepRequest = copy
      let stepStarted = Date()
      // What refs the step gives read as, kept once the batch has cut its answer (`deliver`).
      let hold = ReadingsHold()
      let end = await run(within: deadline.timeIntervalSinceNow) { [self] in
        await Self.$heldReadings.withValue(hold) {
          await Self.$suppressInlineObservations.withValue(true) {
            argv[0].lowercased() == "sleep" ? await sleep(argv, json: request.json) : await handle(stepRequest)
          }
        }
      }
      var response: DewResponse
      switch end {
      case .done(let done):
        let commandName = Self.aliases[argv[0].lowercased()] ?? argv[0].lowercased()
        if commandName == "open", done.exitCode == 0, let opened = Self.openedTabID(from: done, json: request.json) {
          openedTabs[index] = opened
        }
        response = done
        if let maxChars, !step.ownMaxChars { response = capped(response, maxChars: maxChars, json: request.json, command: argv[0]) }
        if response.exitCode == 0, hold.delivered {
          // Cut by the batch's cap (a window from the start of the step's answer as it went): what the cap sent of it.
          let capped = response.stdout == done.stdout ? hold.sent
            : Self.sent(response, Output(done.stdout), window: DewOutputWindow(maxChars: maxChars ?? 0), json: request.json)
          deliver(hold.readings, capped)
        }
      case .outOfTime:
        response = DewResponse(exitCode: 6, stderr: "dew batch: its time ran out during this step (it had \(budget.formatted()) s: dew batch --timeout s)")
      case .cancelled: return DewResponse(exitCode: 1, stderr: "dew batch: stopped")
      }
      results.append(StepResult(number: index + 1, step: steps[index], response: response, seconds: Date().timeIntervalSince(stepStarted)))
      if case .outOfTime = end {
        stop = ("its time ran out", 6)
        break
      }
      if DewBatch.stops(after: response.exitCode, keepGoing: keepGoing) { break }
    }
    if stop == nil, results.count == steps.count, results.allSatisfy({ $0.response.exitCode == 0 }), let last = results.last,
       Self.batchObserves(prepared.map(\.argv)),
       case .page(let targetTab) = DewBatchPage.observation(prepared.map(\.argv), batchPage: batchPage,
                                                            changing: Self.pageChangingCommands, aliases: Self.aliases,
                                                            openedTabs: openedTabs) {
      let remaining = deadline.timeIntervalSinceNow
      let observed: BatchObservationResult
      if remaining > 0 {
        let obsEnd = await run(within: remaining) { [self] in
          await batchObservation(last.response, tabName: targetTab, json: request.json)
        }
        switch obsEnd {
        case .done(let out): observed = out
        case .outOfTime, .cancelled:
          observed = Self.partialBatchObservation(last.response, json: request.json, reason: "timed out")
        }
      } else {
        observed = Self.partialBatchObservation(last.response, json: request.json, reason: "timed out")
      }
      results[results.count - 1].response = observed.response
      results[results.count - 1].postActionJSON = observed.postActionJSON
    }
    return batchResponse(results, of: steps.count, stop: stop, keepGoing: keepGoing, json: request.json,
                         seconds: Date().timeIntervalSince(started))
  }

  /// Parses the page id returned by a successful `dew open` step (for observing `open --background` too).
  static func openedTabID(from response: DewResponse, json: Bool) -> String? {
    if json {
      let obj = (try? JSONSerialization.jsonObject(with: Data(response.stdout.utf8))) as? [String: Any]
      return obj?["id"] as? String
    }
    guard let firstLine = response.stdout.split(separator: "\n", maxSplits: 1).first,
          firstLine.hasPrefix("opened ") else { return nil }
    let rest = firstLine.dropFirst("opened ".count)
    let token = rest.prefix { !$0.isWhitespace }
    return token.isEmpty ? nil : String(token)
  }

  private static func partialBatchObservation(_ response: DewResponse, json: Bool, reason: String) -> BatchObservationResult {
    guard json else {
      return BatchObservationResult(
        response: DewResponse(exitCode: response.exitCode,
                              stdout: response.stdout + "\nPost-batch observation unavailable (partial success: the batch already happened; do not retry it): \(reason)",
                              stderr: response.stderr),
        postActionJSON: nil
      )
    }
    return BatchObservationResult(
      response: response,
      postActionJSON: Self.compactJSON(["status": "partial", "actionCompleted": true, "command": "batch", "error": reason])
    )
  }

  /// Commands that change a page, so a batch with one ends with a look at the page (`batchObservation`).
  static let pageChangingCommands = inlineObservationCommands.union(["open", "go", "navigate", "back", "forward", "reload", "scroll"])

  /// A batch ends with a look at the page only when a step changed one and the last step left a page to look at: one of
  /// only reads (`tabs`, `text`, `snapshot`) has nothing new to show, and after `close` the page is gone.
  static func batchObserves(_ steps: [[String]]) -> Bool {
    let names = steps.compactMap(\.first).map { aliases[$0.lowercased()] ?? $0.lowercased() }
    guard let last = names.last, last != "close", last != "quit" else { return false }
    return names.contains { pageChangingCommands.contains($0) }
  }

  /// Adds one bounded read of the page (what changed, or a new page whole) to the final successful batch step. A failed or
  /// partial batch keeps its direct error only, so the agent sees that it must not retry completed work instead of paying
  /// for a second read.
  private func batchObservation(_ response: DewResponse, tabName: String?, json: Bool) async -> BatchObservationResult {
    do {
      let page = try tab(tabName, popups: true)
      let pageArgs = DewArguments(positionals: [], options: ["tab": Self.tabArgument(page)], switches: ["diff"])
      await drawn(page)
      let observation = try await snapshot(pageArgs)
      // Outside any step's hold and never cut afterwards (it cuts its own text by rows): its refs' readings, kept whole.
      deliver(observation.readings, nil)
      guard json else {
        let suffix = "\nPage after (batch):\n" + observation.text
        return BatchObservationResult(
          response: DewResponse(exitCode: response.exitCode, stdout: response.stdout + suffix, stderr: response.stderr),
          postActionJSON: nil
        )
      }
      return BatchObservationResult(
        response: response,
        postActionJSON: Self.compactJSON(["status": "observed", "command": "batch", "diff": observation.data])
      )
    } catch {
      return Self.partialBatchObservation(response, json: json, reason: "\(error)")
    }
  }

  /// A step's arguments, checked as `handle` would before anything runs: a command (not `batch`), options it knows, a
  /// usable window. A step with `--offset` and no `--max-chars` of its own (the one an agent writes after "truncated: …
  /// use --offset N") gets the batch's, so it reads the next part rather than all the rest; so does every `text` and
  /// `html` step without one. `page`: the batch's `--tab`, given to a step that names no page of its own.
  private func prepare(_ argv: [String], maxChars: Int?, page: String?) throws -> PreparedStep {
    let name = argv[0].lowercased()
    if name == "sleep" {
      guard argv.count == 2, let seconds = DewArguments.number(argv[1]), seconds >= 0 else { throw Failure("sleep takes a number of seconds") }
      return PreparedStep(argv: argv, ownMaxChars: false)
    }
    if name == "batch" { throw Failure("a batch can't run another batch: put its steps in this one") }
    guard Self.commands.contains(where: { $0.name == name }) || Self.aliases[name] != nil else {
      throw Failure("no command \"\(argv[0])\" (dew help lists them)")
    }
    let command = Self.aliases[name] ?? name
    var argv = argv
    if let page {
      let takesTab = (Self.commands.first { $0.name == command }?.usage.contains("--tab") ?? false) || DewBatchPage.barePageCommands.contains(command)
      argv = DewBatchPage.step(argv, page: page, command: command, takesTab: takesTab)
    }
    let args = try DewArguments(parsing: Array(argv.dropFirst()))
    if try ownBudget(command, args) {
      // Its own budget, given the batch's when it has none (at least what it takes).
      guard args[option: DewOutputWindow.maxCharsOption] == nil, let maxChars else { return PreparedStep(argv: argv, ownMaxChars: true) }
      var withCap = argv
      withCap.insert(contentsOf: ["--\(DewOutputWindow.maxCharsOption)", String(max(maxChars, Self.snapshotMinChars))], at: 1)
      return PreparedStep(argv: withCap, ownMaxChars: true)
    }
    let window = try DewOutputWindow(args)
    // `text` and `html` cut their own text, so they get the cap as an option: their output can't be cut afterwards
    // without cutting its header off.
    let cutsItsOwn = Self.commandsThatCutTheirOwnText.contains(command)
    guard window != nil || (cutsItsOwn && maxChars != nil) else { return PreparedStep(argv: argv, ownMaxChars: false) }
    guard window?.maxChars == nil, let maxChars else { return PreparedStep(argv: argv, ownMaxChars: true) }
    var withCap = argv
    withCap.insert(contentsOf: ["--\(DewOutputWindow.maxCharsOption)", String(maxChars)], at: 1)
    return PreparedStep(argv: withCap, ownMaxChars: true)
  }

  /// The batch's `--max-chars` on a step without a window of its own: only output longer than that is cut (as
  /// `--max-chars` would cut it), so a short answer, `open`'s page id say, stays as the step gave it.
  private func capped(_ response: DewResponse, maxChars: Int, json: Bool, command: String) -> DewResponse {
    guard response.exitCode == 0 else { return response }
    let output: Output
    if json {
      guard let data = try? JSONSerialization.jsonObject(with: Data(response.stdout.utf8), options: [.fragmentsAllowed]) else { return response }
      guard ((data as? String) ?? Self.compactJSON(data)).count > maxChars else { return response }
      output = Output("", data: data)
    } else {
      guard response.stdout.count > maxChars else { return response }
      output = Output(response.stdout)
    }
    guard var cut = try? windowed(output, DewOutputWindow(maxChars: maxChars), json: json, command: command) else { return response }
    cut.stderr = [response.stderr, cut.stderr].filter { !$0.isEmpty }.joined(separator: "\n")
    return cut
  }

  /// `sleep N`: the one step that isn't a command.
  private func sleep(_ argv: [String], json: Bool) async -> DewResponse {
    let seconds = DewArguments.number(argv[1]) ?? 0
    try? await Task.sleep(for: .seconds(seconds))
    return DewResponse(stdout: json ? Self.json(["slept": seconds]) : "slept \(seconds.formatted()) s")
  }

  /// Runs `body` until it ends, the time runs out, or the tool leaves; in the last two it's canceled and left to stop.
  private func run<Value: Sendable>(within seconds: TimeInterval, _ body: @escaping @MainActor () async -> Value) async -> StepEnd<Value> {
    // Already canceled, the cancel's answer would come after `body` had started: it would run anyway.
    guard !Task.isCancelled else { return .cancelled }
    guard seconds > 0 else { return .outOfTime }
    let race = Race<StepEnd<Value>>()
    var work: Task<Void, Never>?, clock: Task<Void, Never>?
    defer {
      work?.cancel()
      clock?.cancel()
    }
    return await withTaskCancellationHandler {
      (try? await withCheckedThrowingContinuation { continuation in
        race.continuation = continuation
        work = Task { @MainActor in race.finish(.success(.done(await body()))) }
        clock = Task { @MainActor in
          try? await Task.sleep(for: .seconds(seconds))
          if !Task.isCancelled { race.finish(.success(.outOfTime)) }
        }
      }) ?? .cancelled
    } onCancel: {
      Task { @MainActor in race.finish(.success(.cancelled)) }
    }
  }

  /// Text: each step as typed and what it printed, then how it went. JSON: a line per step, then `{"summary": …}`.
  private func batchResponse(_ results: [StepResult], of total: Int, stop: (reason: String, code: Int32)?, keepGoing: Bool,
                             json: Bool, seconds: Double) -> DewResponse {
    let ran = results.map(\.ran)
    let failed = ran.filter { $0.exitCode != 0 }
    let exitCode = DewBatch.exitCode(ran, stop: stop)
    let notRun = total - results.count
    let problem = DewBatch.problem(ran, of: total, stop: stop, keepGoing: keepGoing)
    if json {
      var lines = results.map { result -> String in
        var line: [String: Any] = ["step": result.number, "command": result.step.args[0], "exitCode": result.response.exitCode,
                                   "seconds": (result.seconds * 1000).rounded() / 1000, "stderr": result.response.stderr]
        let stdout = result.response.stdout
        var payload: Any = stdout.isEmpty ? NSNull()
          : (try? JSONSerialization.jsonObject(with: Data(stdout.utf8), options: [.fragmentsAllowed])) ?? stdout
        if let postActionJSON = result.postActionJSON,
           let postAction = try? JSONSerialization.jsonObject(with: Data(postActionJSON.utf8)) {
          // Always attach on the step envelope (even when `data` is an array or scalar), and also inside `data` when it
          // is an object for callers reading `step.data.postAction`.
          line["postAction"] = postAction
          if var dict = payload as? [String: Any] {
            dict["postAction"] = postAction
            payload = dict
          }
        }
        line["data"] = payload
        if let number = result.step.line { line["line"] = number }
        return Self.compactJSON(line)
      }
      lines.append(Self.compactJSON(["summary": [
        "steps": total, "ran": results.count, "notRun": notRun, "ok": problem == nil, "failed": failed.map(\.number),
        "exitCode": exitCode, "seconds": (seconds * 1000).rounded() / 1000, "stopped": orNull(stop?.reason),
      ] as [String: Any]]))
      return DewResponse(exitCode: exitCode, stdout: lines.joined(separator: "\n"), stderr: problem.map { "dew batch: \($0)" } ?? "")
    }

    var transcript: [String] = []
    for result in results {
      transcript.append("[\(result.number)/\(total)] \(Self.clip(DewBatch.display(result.step.args), 100))")
      for part in [result.response.stdout, result.response.stderr] where !part.isEmpty {
        transcript.append(part.hasSuffix("\n") ? String(part.dropLast()) : part)
      }
    }
    if problem == nil { transcript.append("done: \(total) step\(total == 1 ? "" : "s") in \(String(format: "%.2f", seconds)) s") }
    return DewResponse(exitCode: exitCode, stdout: transcript.joined(separator: "\n"), stderr: problem.map { "dew batch: \($0)" } ?? "")
  }
}
