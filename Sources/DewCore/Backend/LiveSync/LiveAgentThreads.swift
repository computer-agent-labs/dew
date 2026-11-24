import Foundation

/// Agents' threads as live sync's records: `agentthread` (the thread, never its tab, folder, session or conversation),
/// `agentevent` (what happened in
/// it, one each; not in `structure`, so a join or a trim never takes one for deleted) and `agentretired` (a thread taken
/// back for good; never deleted, not in `structure`). Each record stays within the server's 16 KiB (no server change).
extension LiveSyncRecords {
  public nonisolated static let agentThread = "agentthread"
  public nonisolated static let agentEvent = "agentevent"
  /// A thread deleted, or whose source turned private (`BrowserLibrary.retiredAgentThreads`): its field `at` (seconds).
  public nonisolated static let agentRetired = "agentretired"

  /// The server's limit for a record (`live.ts` `MAX_RECORD_BYTES`), less room for what a push adds around the fields.
  public nonisolated static let maxRecordBytes = 16 * 1024 - 512
  /// A waiting request's words on a thread's record: the card says the rest.
  nonisolated static let maxPendingTitleBytes = 1024
  /// A thread's words and its agent's name on its record (the person may name a chat at any length; the record must fit).
  nonisolated static let maxTitleBytes = 1024
  nonisolated static let maxNameBytes = 256

  // MARK: Threads

  /// A thread as its record, or nil when it doesn't sync (`BrowserLibrary.agentThreadSyncs`). This Mac's own thread names
  /// this Mac when it has no Mac yet (stamped on its first upload, `settleAgentThreadSync`). Which Mac runs it and what
  /// its run is doing (`execution`, `executionMac`, `executionMacName`) are only ever in the record of the Mac that runs it: another Mac's thread's
  /// record leaves them out, so nothing of them is ever written from here, its server row or none. Its words are cut (`maxTitleBytes`), so a thread's record always fits.
  static func agentThreadRecord(_ thread: AgentThread, in sources: LiveSyncSources) -> LiveFields? {
    guard sources.library.agentThreadSyncs(thread) else { return nil }
    var fields: LiveFields = [
      "kind": .string(thread.kind.rawValue),
      "agentName": .string(clipped(thread.agentName, to: maxNameBytes)),
      "title": LiveValue(thread.title.map { clipped($0, to: maxTitleBytes) }),
      "titleSource": LiveValue(thread.titleSource?.rawValue),
      "sourceWorkspace": LiveValue(thread.sourceWorkspaceID),
      "sourceProfile": LiveValue(thread.sourceProfileID),
      "surface": .string(thread.surface.rawValue),
      "archived": LiveValue(seconds(thread.archivedAt)),
      "readAt": LiveValue(seconds(thread.readAt)),
      "usedAt": LiveValue(seconds(thread.usedAt)),
      "created": .number(thread.createdAt.timeIntervalSince1970),
      "lastMessage": LiveValue(seconds(thread.lastMessageAt)),
      "lastActivity": LiveValue(seconds(thread.lastActivityAt)),
    ]
    guard !thread.isRemote else { return fields }
    let mac = thread.executionMacID ?? sources.deviceID
    fields["executionMac"] = LiveValue(mac)
    fields["executionMacName"] = LiveValue(thread.executionMacName ?? (mac != nil && mac == sources.deviceID ? sources.deviceName : nil))
    fields["execution"] = executionValue(thread)
    return fields
  }

  /// What its run is doing: its state, run, and the request it waits on (its words cut to `maxPendingTitleBytes`).
  static func executionValue(_ thread: AgentThread) -> LiveValue {
    .object([
      "state": .string(thread.state.rawValue),
      "runId": LiveValue(thread.runID),
      "pendingId": LiveValue(thread.pendingRequest?.id),
      "pendingTitle": LiveValue(thread.pendingRequest.map { clipped($0.title, to: maxPendingTitleBytes) }),
    ])
  }

  // MARK: Events

  /// An event as its record, or nil when its thread doesn't sync (or isn't here). The person's words go as they are:
  /// one too long for a record never got in (`agentReplyTooLong`); an agent's were cut when they were kept.
  static func agentEventRecord(_ event: AgentThreadEvent, in library: BrowserLibrary) -> LiveFields? {
    guard let thread = library.agentThread(event.threadID), library.agentThreadSyncs(thread) else { return nil }
    let fields = agentEventFields(event)
    return fits(fields) ? fields : nil
  }

  static func agentEventFields(_ event: AgentThreadEvent) -> LiveFields {
    [
      "thread": .string(event.threadID.uuidString),
      "kind": .string(event.kind.rawValue),
      "author": .string(event.author.rawValue),
      "text": .string(event.text),
      "requestId": LiveValue(event.requestID),
      "created": .number(event.createdAt.timeIntervalSince1970),
      "claimed": LiveValue(seconds(event.claimedAt)),
      "delivery": LiveValue(event.delivery?.rawValue),
      "deliveryNote": LiveValue(event.deliveryNote),
      "fromMac": LiveValue(event.fromMac),
    ]
  }

  /// Why the person's words can't go to an agent on another Mac, or nil when they fit a record (checked
  /// before they're taken, with what to do about it).
  public static func agentReplyTooLong(_ text: String, thread: UUID) -> String? {
    let event = AgentThreadEvent(threadID: thread, kind: .reply, author: .person, text: text, delivery: .sending,
                                 deliveryNote: String(repeating: "x", count: 120), fromMac: String(repeating: "x", count: 64))
    let size = recordBytes(agentEventFields(event))
    guard size > maxRecordBytes else { return nil }
    let room = maxRecordBytes - (size - text.utf8.count)
    return "This reply is too long to send to another Mac (\(kilobytes(text.utf8.count)) KB; up to \(kilobytes(room)) KB). Shorten it, or send it in parts."
  }

  private static func kilobytes(_ bytes: Int) -> Int { max(1, Int((Double(bytes) / 1024).rounded())) }

  // MARK: Retired

  static func agentRetiredRecord(_ at: Date) -> LiveFields { ["at": .number(at.timeIntervalSince1970)] }

  // MARK: Sizes

  /// A record's size as a push sends it (`{field: [value, time]}`, as JSON, UTF-8: never less than the server counts).
  nonisolated static func recordBytes(_ fields: LiveFields) -> Int {
    let set = fields.mapValues { LiveValue.array([$0, .number(1_800_000_000_000)]) }
    return (try? JSONEncoder().encode(set).count) ?? .max
  }

  nonisolated static func fits(_ fields: LiveFields) -> Bool { recordBytes(fields) <= maxRecordBytes }

  nonisolated static func clipped(_ text: String, to bytes: Int) -> String {
    guard text.utf8.count > bytes else { return text }
    var out = ""
    var used = 0
    for ch in text {
      let n = String(ch).utf8.count
      if used + n > bytes - 3 { break }
      out.append(ch)
      used += n
    }
    return out + "…"
  }

  // MARK: Records by item

  /// The records of the threads, events and retirements the change log names, and of the threads whose source
  /// workspace changed (it may have turned private).
  static func agentRecords(for drained: ModelChangeLog.Drained, in sources: LiveSyncSources) -> [LiveRecordKey: LiveFields?] {
    let library = sources.library
    var out: [LiveRecordKey: LiveFields?] = [:]
    var threads = drained.agentThreads
    if !drained.workspaces.isEmpty {
      let changed = Set(drained.workspaces.map(\.id))
      for thread in library.agentThreads where thread.sourceWorkspaceID.map(changed.contains) == true { threads.insert(thread.id) }
    }
    for id in threads {
      out[LiveRecordKey(agentThread, id.uuidString)] = .some(library.agentThread(id).flatMap { agentThreadRecord($0, in: sources) })
    }
    for id in drained.agentThreadEvents {
      out[LiveRecordKey(agentEvent, id.uuidString)] = .some(library.agentThreadEvent(id).flatMap { agentEventRecord($0, in: library) })
    }
    if drained.settings.contains(SettingKey.retiredAgentThreads) {
      for (id, at) in library.retiredAgentThreads { out[LiveRecordKey(agentRetired, id.uuidString)] = .some(agentRetiredRecord(at)) }
    }
    return out
  }

  /// Every thread, event and retirement that syncs.
  static func allAgentRecords(_ sources: LiveSyncSources) -> [LiveRecordKey: LiveFields] {
    let library = sources.library
    var out: [LiveRecordKey: LiveFields] = [:]
    for thread in library.agentThreads {
      guard let fields = agentThreadRecord(thread, in: sources) else { continue }
      out[LiveRecordKey(agentThread, thread.id.uuidString)] = fields
      for event in library.agentThreadEvents(thread.id) {
        if let r = agentEventRecord(event, in: library) { out[LiveRecordKey(agentEvent, event.id.uuidString)] = r }
      }
    }
    for (id, at) in library.retiredAgentThreads { out[LiveRecordKey(agentRetired, id.uuidString)] = agentRetiredRecord(at) }
    return out
  }

  /// One of them by its key, as this Mac has it now.
  static func agentRecord(for key: LiveRecordKey, in sources: LiveSyncSources) -> LiveFields? {
    let library = sources.library
    guard let id = UUID(uuidString: key.id) else { return nil }
    switch key.collection {
    case agentThread: return library.agentThread(id).flatMap { agentThreadRecord($0, in: sources) }
    case agentEvent: return library.agentThreadEvent(id).flatMap { agentEventRecord($0, in: library) }
    case agentRetired: return library.retiredAgentThreads[id].map(agentRetiredRecord)
    default: return nil
    }
  }

  /// The thread a record of `agentthread`, `agentevent` or `agentretired` belongs to (an event's from its fields).
  nonisolated static func agentThreadID(of key: LiveRecordKey, fields: LiveFields?) -> UUID? {
    switch key.collection {
    case agentThread, agentRetired: return UUID(uuidString: key.id)
    case agentEvent: return fields?["thread"]?.string.flatMap(UUID.init(uuidString:))
    default: return nil
    }
  }
}
