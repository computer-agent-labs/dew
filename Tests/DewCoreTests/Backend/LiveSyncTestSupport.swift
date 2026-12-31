import Foundation
import Observation
import XCTest
@testable import DewCore

/// An in-memory Dew server for live sync tests: email sign-in, `GET /v1/me`, and the records API with the server's merge
/// rules (the later field time wins, equal times go to the larger device id, tombstones, a whole
/// record made after its delete comes back, epochs) and its sealing rules (one key per epoch, a sealed epoch's records
/// only sealed and under the account's key with opaque ids where ids say something, the scrub after `migrated`, 426 to a
/// caller that doesn't seal). Several Macs (backends) can share one.
final class FakeLiveServer: DewHTTPTransport, @unchecked Sendable {
  struct Row {
    var collection: String
    var id: String
    var seq: Int
    var device: String
    var fields: [String: Any]
    var times: [String: Double]
    var deletedAt: Double?
  }

  static let accountID = UUID(uuidString: "5E0C4E7A-1D2B-4C3D-8E9F-0A1B2C3D4E5F")!

  private let lock = NSLock()
  private var rows: [String: Row] = [:]
  private var rowsBySeq: [Int: Row] = [:]

  private func storeRow(_ key: String, _ row: Row) {
    if let old = rows[key] { rowsBySeq[old.seq] = nil }
    rows[key] = row
    rowsBySeq[row.seq] = row
  }

  private func removeRow(_ key: String) {
    if let old = rows.removeValue(forKey: key) { rowsBySeq[old.seq] = nil }
  }

  private func clearRows() {
    rows = [:]
    rowsBySeq = [:]
  }

  /// Conservative upper bound on the JSON byte length of an untyped JSON value.
  static func estimatedJSONSize(_ value: Any) -> Int {
    if let s = value as? String { return s.utf8.count * 6 + 2 }
    if value is NSNull { return 4 }
    if value is Bool || value is NSNumber { return 24 }
    if let array = value as? [Any] { return array.reduce(2) { $0 + estimatedJSONSize($1) + 1 } }
    if let dict = value as? [String: Any] { return dict.reduce(2) { $0 + $1.key.utf8.count * 6 + 4 + estimatedJSONSize($1.value) } }
    return Int.max / 4
  }

  private static func jsonValuesEqual(_ a: Any?, _ b: Any?) -> Bool {
    let lhs = a ?? NSNull(), rhs = b ?? NSNull()
    if lhs is NSNull || rhs is NSNull { return lhs is NSNull && rhs is NSNull }
    if let ls = lhs as? String, let rs = rhs as? String { return ls == rs }
    if let ln = lhs as? NSNumber, let rn = rhs as? NSNumber {
      if CFGetTypeID(ln) != CFGetTypeID(rn) { return false }
      return ln == rn
    }
    return (try? JSONSerialization.data(withJSONObject: [lhs])) == (try? JSONSerialization.data(withJSONObject: [rhs]))
  }
  private var seq = 0
  private var _epoch = 0
  private var _pushes = 0
  private var _offline = false
  private var floor = 0
  /// The account is sealed on the server: kept across Reset account.
  private var sealedAccount = false
  /// The account is switched on for encrypted sync: answers say `seal`.
  var sealsAccount: Bool {
    get { lock.withLock { _sealsAccount } }
    set { lock.withLock { _sealsAccount = newValue } }
  }
  private var _sealsAccount = false
  /// How far the server's rollout has gone (`manual`, `new` or `nudge`, as the mock takes it), and the account's Macs on
  /// an older Dew (when each last synced, ms): `GET /v1/sync/encryption`'s answer, as the server makes it.
  var encryptionStage: String {
    get { lock.withLock { _encryptionStage } }
    set { lock.withLock { _encryptionStage = newValue } }
  }
  private var _encryptionStage = "manual"
  var olderMacs: [Double] {
    get { lock.withLock { _olderMacs } }
    set { lock.withLock { _olderMacs = newValue } }
  }
  private var _olderMacs: [Double] = []
  /// The server's clock for join requests (`opened`, their 15 minutes), ms.
  var serverNow: Double {
    get { lock.withLock { _serverNow ?? Date().timeIntervalSince1970 * 1000 } }
    set { lock.withLock { _serverNow = newValue } }
  }
  private var _serverNow: Double?
  /// Join requests made in the last hour (at most 5).
  private var joinTimes: [Double] = []

  /// A join request runs out, as the server's `expireJoin` after 15 minutes.
  func expireJoin(_ id: String) {
    lock.withLock {
      guard let row = rows["keyjoin/\(id)"], row.deletedAt == nil else { return }
      seq += 1
      storeRow("keyjoin/\(id)", Row(collection: "keyjoin", id: id, seq: seq, device: "server", fields: [:], times: [:], deletedAt: _serverNow ?? Date().timeIntervalSince1970 * 1000))
    }
  }

  /// A join request written straight in, as a server that makes them up would (no limits, any id).
  func plantJoin(_ id: String, commit: String = SyncJoin.Asker().commit, name: String = "MacBook Air") {
    lock.withLock {
      let now = _serverNow ?? Date().timeIntervalSince1970 * 1000
      seq += 1
      storeRow("keyjoin/\(id)", Row(collection: "keyjoin", id: id, seq: seq, device: id, fields: ["name": name, "commit": commit, "made": now, "opened": now],
                                    times: ["name": now, "commit": now, "made": now, "opened": now], deletedAt: nil))
    }
  }

  /// Rewrites a row's field as a server in the middle would (a join request's keys).
  func tamper(_ collection: String, _ id: String, _ field: String, _ value: Any) {
    lock.withLock {
      guard var row = rows["\(collection)/\(id)"] else { return }
      seq += 1
      row.fields[field] = value
      row.seq = seq
      storeRow("\(collection)/\(id)", row)
    }
  }

  var epoch: Int { lock.withLock { _epoch } }
  /// Pushes received.
  var pushes: Int { lock.withLock { _pushes } }
  /// Pulls name a doorbell (`live.ts`'s `doorbell`), as a deployment that takes WebSockets: the Macs subscribe (with
  /// `FakeDoorbells` as Convex's client) rather than poll.
  var rings: Bool {
    get { lock.withLock { _rings } }
    set { lock.withLock { _rings = newValue } }
  }
  private var _rings = false
  /// The account's sync row as the doorbell's query answers it.
  var ring: ConvexDoorbell.Ring { lock.withLock { ConvexDoorbell.Ring(epoch: _epoch, seq: seq, format: _accountFormat) } }
  /// Every request fails as if the Mac were offline.
  var offline: Bool {
    get { lock.withLock { _offline } }
    set { lock.withLock { _offline = newValue } }
  }
  /// Reset account is applied, but its answer never reaches the Mac (a timeout or a dropped connection).
  var loseResetAnswer: Bool {
    get { lock.withLock { _loseResetAnswer } }
    set { lock.withLock { _loseResetAnswer = newValue } }
  }
  private var _loseResetAnswer = false
  /// The records API refuses the token (401), as for an expired session; `GET /v1/me` still answers.
  var refusesRecords: Bool {
    get { lock.withLock { _refusesRecords } }
    set { lock.withLock { _refusesRecords = newValue } }
  }
  private var _refusesRecords = false
  /// Refuses a cookie wipe as `live.ts` does (`cookieWipe`): a push emptying 5 or more sites that have cookies, and that
  /// device's empty sets for 15 minutes after. Off: the server from before the refusal.
  var refusesCookieWipes: Bool {
    get { lock.withLock { _refusesCookieWipes } }
    set { lock.withLock { _refusesCookieWipes = newValue } }
  }
  private var _refusesCookieWipes = true
  /// Every cookie set pushed, in order: its id, and whether it was marked `cleared`.
  var cookieSetsPushed: [(id: String, cleared: Bool)] { lock.withLock { _cookieSetsPushed } }
  private var _cookieSetsPushed: [(id: String, cleared: Bool)] = []
  private var cookieWipes: [String: Date] = [:]
  /// When the server deleted the account's cookie sets (`clearCookies`), as `live.ts`'s `cookiesClearedAt`.
  private var cookiesClearedAt: Double?
  /// The devices that pushed, and those whose last push said they send cookie sets back (`X-Dew-Cookie-Restores`): as
  /// `live.ts`'s `cookiesClearedFor`, answers say when the sets went only once every one does.
  private var pushers: Set<String> = []
  private var restorers: Set<String> = []
  /// Whether answers say when the cookie sets went (`cookiesCleared`).
  var saysCookiesCleared: Bool { lock.withLock { cookiesClearedAt != nil && pushers.isSubset(of: restorers) } }

  /// The server deletes the account's cookie sets (no Mac syncs cookies, `live.ts`'s `clearCookies`): outright, with no
  /// tombstones and no new sequence number, at `at` (ms).
  func clearCookies(at: Double) {
    lock.withLock {
      for (key, row) in rows where row.collection == LiveSyncRecords.cookies { removeRow(key) }
      cookiesClearedAt = at
    }
  }

  /// The account's sync format (`live.ts`, "Sync format"): a push or pull below it is refused with 426, and a push
  /// above it raises it.
  var accountFormat: Int {
    get { lock.withLock { _accountFormat } }
    set { lock.withLock { _accountFormat = newValue } }
  }
  private var _accountFormat = 0
  /// The format each push and pull of the records API sent (nil: none), in order.
  /// The highest sync format the server knows (live.ts's `LIVE_FORMAT`), which its pages say with the account's; nil: a
  /// server from before format 1, whose pages say neither.
  var formatsKnown: Int? {
    get { lock.withLock { _formatsKnown } }
    set { lock.withLock { _formatsKnown = newValue } }
  }
  private var _formatsKnown: Int? = 2
  var formatsSent: [Int?] { lock.withLock { _formatsSent } }
  private var _formatsSent: [Int?] = []

  func row(_ collection: String, _ id: String) -> Row? { lock.withLock { rows["\(collection)/\(id)"] } }

  /// "Reset account": a new epoch, no records. A sealed account stays sealed, its new epoch waiting for a key.
  /// Reset account (`DELETE /v1/sync`), as `sync.ts`'s: a new epoch; on a sealed account the key it names goes in with it
  /// (`keep`: the account's key and its recovery wrap carried over; `key`: a new key's id).
  /// A reset naming neither (an older build's, or a test's own) leaves the epoch waiting for a Mac to send its key.
  func reset(_ body: [String: Any] = [:]) {
    lock.withLock {
      let account = rows["synckey/account"], wrap = rows["synckey/recovery"]
      _epoch += 1
      clearRows()
      guard sealedAccount else { return }
      let now = Date().timeIntervalSince1970 * 1000
      func put(_ id: String, _ fields: [String: Any], device: String) {
        seq += 1
        storeRow("synckey/\(id)", Row(collection: "synckey", id: id, seq: seq, device: device, fields: fields,
                                      times: fields.mapValues { _ in now }))
      }
      if let keep = body["keep"] as? String, let account, account.deletedAt == nil, account.fields["keyId"] as? String == keep {
        put("account", ["keyId": keep, "made": account.fields["made"] ?? now, "migrated": now], device: account.device)
        if let wrap, wrap.deletedAt == nil, wrap.fields["keyId"] as? String == keep { put("recovery", wrap.fields, device: wrap.device) }
      } else if let key = body["key"] as? [String: Any], let id = key["keyId"] as? String {
        put("account", ["keyId": id, "made": key["made"] ?? now, "migrated": now], device: "dew-reset")
      }
    }
  }

  /// The most changes one push carried (the server takes at most `maxChangesPerPush`, 500 in production).
  var mostChangesPushed: Int { lock.withLock { _mostChangesPushed } }
  private var _mostChangesPushed = 0
  /// Maximum changes accepted in one push (500 in production; lowered in tests exercising the cap).
  var maxChangesPerPush: Int {
    get { lock.withLock { _maxChangesPerPush } }
    set { lock.withLock { _maxChangesPerPush = newValue } }
  }
  private var _maxChangesPerPush = 500

  /// Awaited before a push is taken in, with its device and changes (a test acts at a given push).
  var beforePushChanges: (@Sendable (_ device: String, _ changes: [[String: Any]]) async throws -> Void)? {
    get { lock.withLock { _beforePushChanges } }
    set { lock.withLock { _beforePushChanges = newValue } }
  }
  private var _beforePushChanges: (@Sendable (String, [[String: Any]]) async throws -> Void)?

  // Version history, its restore only: a version is the sidebar and Shelves records as
  // they are now; `POST /v1/sync/versions/restore` writes them back whole with times newer than every one the server
  // has, and deletes the restorable records made since (but profiles). The private-workspace rule is the server's
  // (its own tests).
  static let restorable: Set<String> = ["workspace", "page", "folder", "divider", "applet", "favorite", "profile", "bookmark"]
  private var versions: [String: [String: Row]] = [:]
  /// Restores asked for.
  private(set) var restores = 0
  /// The server's clock for a restore's times (ms); nil: just after every time it has.
  var restoreTime: Double?
  /// The restore answers as a long one does: 200 with spaces before its JSON; with `restoreFailsLate`, an error body.
  var restoreStreams = false
  var restoreFailsLate = false

  /// Keeps the sidebar and Shelves as a version; returns its id.
  func snapshot() -> String {
    lock.withLock {
      let id = UUID().uuidString
      versions[id] = rows.filter { Self.restorable.contains($0.value.collection) && $0.value.deletedAt == nil }
      return id
    }
  }

  private func restore(_ id: String) -> [String: Any]? {
    guard let version = versions[id] else { return nil }
    restores += 1
    let at = restoreTime ?? (rows.values.flatMap { Array($0.times.values) + [$0.deletedAt ?? 0] }.max() ?? 0) + 1
    var removed: [String] = []
    for (key, row) in rows where Self.restorable.contains(row.collection) && row.deletedAt == nil && version[key] == nil && row.collection != "profile" {
      seq += 1
      storeRow(key, Row(collection: row.collection, id: row.id, seq: seq, device: "dew-restore", fields: [:], times: [:], deletedAt: at))
      if row.collection == "workspace" { removed.append(row.id) }
    }
    for (key, row) in version {
      seq += 1
      storeRow(key, Row(collection: row.collection, id: row.id, seq: seq, device: "dew-restore", fields: row.fields,
                        times: row.fields.mapValues { _ in at }))
    }
    return ["seq": seq, "at": 0, "workspaces": version.values.filter { $0.collection == "workspace" }.count,
            "pages": version.values.filter { $0.collection == "page" }.count, "addBack": [], "removed": removed]
  }

  /// A change from another Mac (an older build's, say), merged as its push would be.
  func inject(_ collection: String, _ id: String, device: String, create: Bool = false, fields: [String: Any],
              at time: Double = Date().timeIntervalSince1970 * 1000) {
    lock.withLock { _ = merge(["collection": collection, "id": id, "set": fields.mapValues { [$0, time] as [Any] }, "create": create], device: device) }
  }

  /// A delete from another Mac, merged as its push would be.
  func injectDelete(_ collection: String, _ id: String, device: String, at time: Double = Date().timeIntervalSince1970 * 1000) {
    lock.withLock { _ = merge(["collection": collection, "id": id, "delete": time], device: device) }
  }

  /// Rows of a collection, by id.
  func rows(_ collection: String) -> [Row] { lock.withLock { rows.values.filter { $0.collection == collection } } }

  /// The server's `prune`: tombstones go, and a cursor older than the newest of them downloads everything again.
  func pruneTombstones() {
    lock.withLock {
      for (key, row) in rows where row.deletedAt != nil {
        floor = max(floor, row.seq)
        removeRow(key)
      }
    }
  }

  /// Pulls that go through before the next ones fail (a download cut off half-way); nil: all go through.
  var pullsBeforeFailing: Int? {
    get { lock.withLock { _pullsBeforeFailing } }
    set { lock.withLock { _pullsBeforeFailing = newValue } }
  }
  private var _pullsBeforeFailing: Int?

  /// The next push is taken in, but its answer is lost on the way back (the Mac sees a dropped connection).
  var losesNextPushAnswer: Bool {
    get { lock.withLock { _losesNextPushAnswer } }
    set { lock.withLock { _losesNextPushAnswer = newValue } }
  }
  private var _losesNextPushAnswer = false

  /// The paths asked for, in order.
  var requests: [String] { lock.withLock { _requests } }
  private var _requests: [String] = []

  /// Awaited before a push is taken in (a test holds a sync half-way); throwing refuses it.
  var beforePush: (@Sendable () async throws -> Void)? {
    get { lock.withLock { _beforePush } }
    set { lock.withLock { _beforePush = newValue } }
  }
  private var _beforePush: (@Sendable () async throws -> Void)?

  /// Awaited before a pull is answered (a test acts while a sync is between two pages).
  var beforePull: (@Sendable () async throws -> Void)? {
    get { lock.withLock { _beforePull } }
    set { lock.withLock { _beforePull = newValue } }
  }
  private var _beforePull: (@Sendable () async throws -> Void)?

  /// At most this many rows a pulled page (a longer history's pages), whatever the app asks for.
  var pullPageLimit: Int? {
    get { lock.withLock { _pullPageLimit } }
    set { lock.withLock { _pullPageLimit = newValue } }
  }
  private var _pullPageLimit: Int?

  func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    lock.withLock { _requests.append(request.url?.path ?? "") }
    if offline { throw URLError(.notConnectedToInternet) }
    let url = request.url!
    let method = request.httpMethod ?? "GET"
    if method == "POST", url.path == "/v1/sync/records", let beforePush { try await beforePush() }
    if method == "POST", url.path == "/v1/sync/records", let beforePushChanges,
       let pushed = request.httpBody.flatMap({ try? JSONSerialization.jsonObject(with: $0) }) as? [String: Any] {
      try await beforePushChanges(pushed["deviceId"] as? String ?? "", pushed["changes"] as? [[String: Any]] ?? [])
    }
    // A sealed account answers a caller that doesn't seal (an older Dew, the iOS app) with 426, as live.ts does.
    if url.path.hasPrefix("/v1/sync"), url.path != "/v1/sync/head", lock.withLock({ sealedAccount }),
       request.value(forHTTPHeaderField: "X-Dew-Sealing") != "1" {
      return (try! JSONSerialization.data(withJSONObject: ["error": ["code": "update_required", "message": "Update Dew to keep syncing."]]),
              HTTPURLResponse(url: url, statusCode: 426, httpVersion: nil, headerFields: nil)!)
    }
    if url.path == "/v1/sync/records", refusesRecords {
      return (try! JSONSerialization.data(withJSONObject: ["error": ["code": "unauthorized", "message": "expired"]]),
              HTTPURLResponse(url: url, statusCode: 401, httpVersion: nil, headerFields: nil)!)
    }
    let body = (request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
    func json(_ object: Any, _ status: Int = 200) -> (Data, HTTPURLResponse) {
      (try! JSONSerialization.data(withJSONObject: object), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
    if url.path == "/v1/sync/records" {
      let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
      let sent = method == "POST" ? body["format"] as? Int : query.first { $0.name == "format" }?.value.flatMap { Int($0) }
      let refused = lock.withLock { () -> Int? in
        _formatsSent.append(sent)
        let format = sent ?? 0
        if format < _accountFormat { return _accountFormat }
        if method == "POST", format > _accountFormat { _accountFormat = format }
        return nil
      }
      if let refused { return json(["error": ["code": "update_required", "message": "Update Dew to keep syncing.", "format": refused]], 426) }
    }
    let user: [String: Any] = ["id": Self.accountID.uuidString, "name": "Tester", "email": "tester@example.com", "providers": ["email"]]
    switch (method, url.path) {
    case ("POST", "/v1/auth/email/start"): return json(["sent": true], 202)
    case ("POST", "/v1/auth/email/verify"): return json(["token": "dew_tester", "user": user, "isNew": false])
    case ("GET", "/v1/me"): return json(["user": user, "sync": ["head": NSNull()]])
    case ("GET", "/v1/sync/head"): return json(["head": NSNull()])
    case ("GET", "/v1/sync/encryption"), ("POST", "/v1/sync/encryption"):
      return lock.withLock { () -> (Data, HTTPURLResponse) in
        let on = _sealsAccount || sealedAccount
        let offer = _encryptionStage != "manual"
        if method == "POST", !on {
          guard offer else { return json(["error": ["code": "not_offered", "message": "Encryption can't be turned on for this account yet."]], 403) }
          _sealsAccount = true
        }
        let nowOn = _sealsAccount || sealedAccount
        return json(["on": nowOn, "sealed": sealedAccount, "offer": offer,
                     "nudge": _encryptionStage == "nudge" && !nowOn && _olderMacs.isEmpty,
                     "olderMacs": _olderMacs.sorted(by: >).map { ["lastSynced": $0] }])
      }
    case ("DELETE", "/v1/sync"):
      reset(body)
      if loseResetAnswer { throw URLError(.timedOut) }
      return json([:], 204)
    case ("GET", "/v1/sync/records"):
      if lock.withLock({ () -> Bool in
        guard let left = _pullsBeforeFailing else { return false }
        _pullsBeforeFailing = left - 1
        return left <= 0
      }) { throw URLError(.networkConnectionLost) }
      let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
      let after = Int(q.first { $0.name == "after" }?.value ?? "0") ?? 0
      let limit = min(Int(q.first { $0.name == "limit" }?.value ?? "500") ?? 500, pullPageLimit ?? .max)
      if let beforePull { try await beforePull() }
      return json(lock.withLock { () -> [String: Any] in
        var out = page(after: after, limit: limit)
        // As live.ts's pull, on a deployment that takes WebSockets.
        if _rings { out["doorbell"] = ["url": "https://doorbell.test", "query": "live:doorbell"] }
        return out
      })
    case ("POST", "/v1/sync/records"):
      let lost = lock.withLock { () -> Bool in
        defer { _losesNextPushAnswer = false }
        return _losesNextPushAnswer
      }
      let restores = request.value(forHTTPHeaderField: "X-Dew-Cookie-Restores") == "1"
      let answer = lock.withLock {
        if let e = body["epoch"] as? Int, e != _epoch {
          return json(["error": ["code": "epoch_changed", "message": "reset", "epoch": _epoch]], 409)
        }
        // As live.ts: more than 500 changes (or `maxChangesPerPush` in tests) is refused whole (400), and nothing of it goes in.
        let count = (body["changes"] as? [Any])?.count ?? 0
        _mostChangesPushed = max(_mostChangesPushed, count)
        if count > _maxChangesPerPush {
          return json(["error": ["code": "bad_request", "message": "`changes` must be a list of at most \(_maxChangesPerPush)."]], 400)
        }
        _pushes += 1
        let device = body["deviceId"] as? String ?? ""
        pushers.insert(device)
        if restores { restorers.insert(device) } else { restorers.remove(device) }
        var echoes: [[String: Any]] = []
        let keyID = body["keyId"] as? String
        var rejected: [[String: Any]] = []
        let changes = body["changes"] as? [[String: Any]] ?? []
        for c in changes where c["collection"] as? String == "cookies" && c["set"] != nil {
          _cookieSetsPushed.append((c["id"] as? String ?? "", c["cleared"] as? Bool == true))
        }
        let wiped = _refusesCookieWipes ? wipe(changes, device: device) : []
        func reject(_ change: [String: Any], _ reason: String) {
          rejected.append(["collection": change["collection"] ?? NSNull(), "id": change["id"] ?? NSNull(), "reason": reason])
        }
        // As live.ts: the key records first (`account` ahead of `recovery`); the rest judged by the key as it stands then.
        func rank(_ c: [String: Any]) -> Int { c["collection"] as? String != "synckey" ? 2 : c["id"] as? String == "account" ? 0 : 1 }
        let ordered = changes.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }
        var encrypted = sealedAccount || ordered.contains { Self.isAccountKey($0.element) }
        for (index, change) in ordered {
          let collection = change["collection"] as? String ?? ""
          if encrypted, LiveSyncRecords.sealedFields[collection] != nil {
            let accountKey = rows["synckey/account"]?.fields["keyId"] as? String
            guard Self.isSealable(change, accountKey: accountKey), let keyID, keyID == accountKey else { reject(change, "invalid"); continue }
          }
          if wiped.contains(index) { reject(change, "stale"); continue }
          if let reason = merge(change, device: device) {
            if reason == "echo" {
              let set = change["set"] as? [String: [Any]] ?? [:]
              echoes.append(["collection": collection, "id": change["id"] ?? "", "device": device, "deleted": false,
                             "fields": set.mapValues { $0[0] }, "times": set.mapValues { $0[1] }])
            } else {
              reject(change, reason)
            }
            continue
          }
          if Self.isAccountKey(change), rows["synckey/account"]?.fields["keyId"] as? String == (change["set"] as? [String: [Any]])?["keyId"]?.first as? String {
            encrypted = true
            sealedAccount = true
            if (change["set"] as? [String: [Any]])?["migrated"] != nil { scrub() }
          }
        }
        var answer = page(after: body["after"] as? Int ?? 0, limit: 500, pusher: device)
        // As live.ts: echoes at the answer's cursor.
        if answer["reset"] == nil, !echoes.isEmpty {
          answer["records"] = (answer["records"] as? [[String: Any]] ?? []) + echoes.map { $0.merging(["seq": answer["cursor"] ?? 0]) { a, _ in a } }
        }
        answer["rejected"] = rejected
        return json(answer)
      }
      if lost { throw URLError(.networkConnectionLost) }
      return answer
    case ("POST", "/v1/sync/versions/restore"):
      let (streams, failsLate) = lock.withLock { (restoreStreams, restoreFailsLate) }
      if failsLate {
        let failure = try! JSONSerialization.data(withJSONObject: ["error": ["code": "restore_interrupted", "message": "The restore was interrupted."]])
        return (Data("   ".utf8) + failure, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
      }
      guard let answer = lock.withLock({ restore(body["id"] as? String ?? "") }) else {
        return json(["error": ["code": "not_found", "message": "That version is gone."]], 404)
      }
      let (data, response) = json(answer)
      return streams ? (Data("   ".utf8) + data, response) : (data, response)
    default:
      return json(["error": ["code": "not_found", "message": "no route"]], 404)
    }
  }

  private func page(after: Int, limit: Int, pusher: String? = nil) -> [String: Any] {
    var out = rawPage(after: after, limit: limit, pusher: pusher)
    if _sealsAccount { out["seal"] = true }
    if let known = _formatsKnown {
      out["format"] = _accountFormat
      out["formats"] = known
    }
    if let cookiesClearedAt, pushers.isSubset(of: restorers) { out["cookiesCleared"] = cookiesClearedAt }
    return out
  }

  private func rawPage(after: Int, limit: Int, pusher: String? = nil) -> [String: Any] {
    if after > 0 && after < floor { return ["epoch": _epoch, "seq": seq, "more": false, "cursor": after, "records": [], "reset": true] }
    var out = unsealedPage(after: after, limit: limit, pusher: pusher)
    // As live.ts: a sealed account says so, its epoch's key there or not yet.
    if sealedAccount { out["sealed"] = true }
    return out
  }

  private func unsealedPage(after: Int, limit: Int, pusher: String?) -> [String: Any] {
    // As live.ts: a window of 4 × limit sequence numbers after the cursor.
    let end = after + limit * 4
    let high = min(end, seq)
    var kept: [Row] = []
    var full = false
    if high > after {
      kept.reserveCapacity(min(limit, high - after))
      for s in (after + 1)...high {
        guard let row = rowsBySeq[s] else { continue }
        if kept.count == limit { full = true; break }
        kept.append(row)
      }
    }
    let more = full || end < seq
    let sent = kept.filter { !($0.device == pusher && $0.collection == "visit" && $0.deletedAt == nil) }
    return ["epoch": _epoch, "seq": seq, "more": more, "cursor": full ? kept.last!.seq : min(max(seq, after), end), "records": sent.map { r -> [String: Any] in
      var o: [String: Any] = ["collection": r.collection, "id": r.id, "seq": r.seq, "device": r.device, "deleted": r.deletedAt != nil,
                              "fields": r.fields, "times": r.times]
      if let d = r.deletedAt { o["deletedAt"] = d }
      return o
    }]
  }

  /// The changes of a cookie wipe, as `live.ts`'s `cookieWipe` finds them: 5 or more empty sets over sites that have
  /// cookies, with the push's other sets over such sites; or, while the device's last wipe is held, its empty sets over
  /// them. An empty set marked `cleared` never counts.
  private func wipe(_ changes: [[String: Any]], device: String) -> Set<Int> {
    // An empty set, readable or sealed (a sealed one says so beside it, `empty`), as the server's `isEmptyCookieSet`.
    func isEmpty(_ c: [String: Any]) -> Bool {
      let set = c["set"] as? [String: [Any]]
      return (set?["cookies"]?.first as? [Any])?.isEmpty == true || (Self.isSealedValue(set?["cookies"]?.first) && set?["empty"]?.first as? Bool == true)
    }
    let over = changes.indices.filter { i in
      let c = changes[i]
      guard c["collection"] as? String == "cookies", !(c["cleared"] as? Bool == true && isEmpty(c)), c["delete"] == nil,
            let row = rows["cookies/\(c["id"] as? String ?? "")"], row.deletedAt == nil else { return false }
      // A sealed set says whether it's empty beside it (`empty`), as on the server.
      return (row.fields["cookies"] as? [Any])?.isEmpty == false || (Self.isSealedValue(row.fields["cookies"]) && row.fields["empty"] as? Bool == false)
    }
    let emptied = over.filter { isEmpty(changes[$0]) }
    let wiped = emptied.count >= 5
    guard !emptied.isEmpty, wiped || (cookieWipes[device] ?? .distantPast) > Date() else { return [] }
    cookieWipes[device] = Date().addingTimeInterval(15 * 60)
    return Set(wiped ? over : emptied)
  }

  /// The server's `OPAQUE_ID` and `SEALED_VALUE`.
  static let opaqueID = try! NSRegularExpression(pattern: "^s/[A-Za-z0-9_-]{16,64}$")
  static let sealedValue = try! NSRegularExpression(pattern: "^e1\\.([A-Za-z0-9_-]{16})\\.[A-Za-z0-9+/]+={0,2}$")

  static func matches(_ regex: NSRegularExpression, _ text: String) -> NSTextCheckingResult? {
    regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
  }

  /// A sealed value (of `keyID`, when given).
  static func isSealedValue(_ value: Any?, keyID: String? = nil) -> Bool {
    guard let text = value as? String, let m = matches(sealedValue, text), let r = Range(m.range(at: 1), in: text) else { return false }
    return keyID == nil || String(text[r]) == keyID
  }

  static func isAccountKey(_ change: [String: Any]) -> Bool {
    change["collection"] as? String == "synckey" && change["id"] as? String == "account"
      && (change["set"] as? [String: [Any]])?["keyId"]?.first is String
  }

  /// As live.ts's `isSealable`: nothing readable in a sealed field (sealed with the account's key, or null), an opaque
  /// id where ids would say something (deletes too).
  static func isSealable(_ change: [String: Any], accountKey: String?) -> Bool {
    let collection = change["collection"] as? String ?? ""
    guard let sealed = LiveSyncRecords.sealedFields[collection] else { return true }
    if LiveSyncRecords.opaqueIDs.contains(collection), matches(opaqueID, change["id"] as? String ?? "") == nil { return false }
    guard let set = change["set"] as? [String: [Any]] else { return true }
    return set.allSatisfy { field, pair in
      !sealed.contains(field) || pair.first is NSNull || isSealedValue(pair.first, keyID: accountKey)
    }
  }

  /// As live.ts's `scrubReadable` after `migrated`: records under readable ids where ids say something go whole
  /// (tombstones too); readable values of sealed fields are emptied at time 0 under the next sequence number.
  private func scrub() {
    for (key, row) in rows {
      guard let sealed = LiveSyncRecords.sealedFields[row.collection] else { continue }
      if LiveSyncRecords.opaqueIDs.contains(row.collection), Self.matches(Self.opaqueID, row.id) == nil {
        removeRow(key)
        continue
      }
      guard row.deletedAt == nil else { continue }
      let readable = row.fields.keys.filter { sealed.contains($0) && !(row.fields[$0] is NSNull) && !Self.isSealedValue(row.fields[$0]) }
      guard !readable.isEmpty else { continue }
      var out = row
      for field in readable {
        out.fields[field] = NSNull()
        out.times[field] = 0
      }
      seq += 1
      out.seq = seq
      storeRow(key, out)
    }
  }

  /// The scrub, now (as after another Mac's `migrated`).
  func scrubNow() { lock.withLock { scrub() } }

  /// The rows the scrub emptied or deleted would show: readable values in a sealed collection's sealed fields, now.
  func readableSealedValues() -> [String] {
    lock.withLock {
      rows.values.flatMap { row -> [String] in
        guard row.deletedAt == nil, let sealed = LiveSyncRecords.sealedFields[row.collection] else { return [] }
        return row.fields.keys.filter { sealed.contains($0) && !(row.fields[$0] is NSNull) && !Self.isSealedValue(row.fields[$0]) }
          .map { "\(row.collection)/\(row.id).\($0)" }
      }
    }
  }

  /// Merges one change as `live.ts` does; the reason when it's refused (too large; a stale cookie set; a second key in
  /// an epoch; a recovery wrap not of the account's key).
  private func merge(_ change: [String: Any], device: String) -> String? {
    let collection = change["collection"] as! String
    let id = change["id"] as! String
    if collection == "keyjoin" { return mergeJoin(change, id: id, device: device) }
    let key = "\(collection)/\(id)"
    let row = rows[key]
    if collection == "synckey", let set = change["set"] as? [String: [Any]] {
      let keyID = set["keyId"]?.first as? String
      if id == "account", let row, row.deletedAt == nil, let known = row.fields["keyId"] as? String, let keyID, keyID != known { return "stale" }
      if id == "recovery", rows["synckey/account"]?.fields["keyId"] as? String != keyID { return "invalid" }
    }
    let sizeLimit = (collection == "cookies" || collection == "tweak" ? 88 : 24) * 1024
    if let set = change["set"], Self.estimatedJSONSize(set) > sizeLimit,
       ((try? JSONSerialization.data(withJSONObject: set))?.count ?? 0) > sizeLimit {
      return "too_large"
    }
    if let base = (change["base"] as? NSNumber)?.doubleValue, let row, row.deletedAt == nil, (row.times["cookies"] ?? 0) > base {
      return "stale"
    }
    func write(_ fields: [String: Any], _ times: [String: Double], _ deletedAt: Double?) {
      seq += 1
      storeRow(key, Row(collection: collection, id: id, seq: seq, device: device, fields: fields, times: times, deletedAt: deletedAt))
      // A cleared range of history: the account's visits in it go too, every Mac's, with no tombstone (`clearVisits`).
      if collection == "historyclear", deletedAt == nil, let until = (fields["until"] as? NSNumber)?.doubleValue {
        let from = (fields["from"] as? NSNumber)?.doubleValue ?? 0
        for (visit, row) in rows where row.collection == "visit" && row.deletedAt == nil {
          if let time = (row.fields["time"] as? NSNumber)?.doubleValue, time >= from, time <= until { removeRow(visit) }
        }
      }
    }
    if let at = change["delete"] as? Double {
      guard let row else { write([:], [:], at); return nil }
      if row.deletedAt != nil { return nil }
      if at >= (row.times.values.max() ?? 0) { write([:], [:], at) }
      return nil
    }
    let set = (change["set"] as? [String: [Any]] ?? [:]).mapValues { (value: $0[0], time: ($0[1] as? NSNumber)?.doubleValue ?? 0) }
    // As live.ts: once the account's cookie sets were deleted, an empty set over a site with none, based on none and not
    // the person's Clear data, is answered as sent and not kept.
    let emptySet = (set["cookies"]?.value as? [Any])?.isEmpty == true
      || (Self.isSealedValue(set["cookies"]?.value) && set["empty"]?.value as? Bool == true)
    if row == nil, cookiesClearedAt != nil, collection == "cookies", emptySet, ((change["base"] as? NSNumber)?.doubleValue ?? 0) <= 0,
       change["cleared"] as? Bool != true { return "echo" }
    guard let row else {
      // Only a whole record makes one (a patch of a pruned one is dropped); but a cookie set, whole in its field, which
      // the server deleted (`clearCookies`), is made again from a change of it.
      if change["create"] as? Bool == true || (collection == "cookies" && set["cookies"] != nil) {
        write(set.mapValues(\.value), set.mapValues(\.time), nil)
      }
      return nil
    }
    if let deletedAt = row.deletedAt {
      if change["create"] as? Bool == true, (set.values.map(\.time).max() ?? 0) > deletedAt { write(set.mapValues(\.value), set.mapValues(\.time), nil) }
      return nil
    }
    var fields = row.fields
    var times = row.times
    var changed = false
    for (field, pair) in set {
      let known = times[field]
      let same = Self.jsonValuesEqual(fields[field], pair.value)
      // As `live.ts`: a sealed value replaces a readable one whatever the times.
      let isSealed = { (v: Any?) in (v as? String)?.hasPrefix("e1.") == true }
      let seals = isSealed(pair.value) && fields[field] != nil && !(fields[field] is NSNull) && !isSealed(fields[field])
      if seals || known == nil || pair.time > known! || (pair.time == known! && device > row.device && !same) {
        fields[field] = pair.value
        times[field] = pair.time
        changed = true
      }
    }
    if changed { write(fields, times, nil) }
    return nil
  }

  /// A join request's change, as live.ts's `mergeJoin`: who writes which field, the first answer wins, 15 minutes, 5 an
  /// hour.
  private func mergeJoin(_ change: [String: Any], id: String, device: String) -> String? {
    let key = "keyjoin/\(id)"
    let open = rows[key].flatMap { $0.deletedAt == nil ? $0 : nil }
    let asker = device == id
    let now = _serverNow ?? Date().timeIntervalSince1970 * 1000
    func write(_ fields: [String: Any], _ times: [String: Double], _ deletedAt: Double?) {
      seq += 1
      storeRow(key, Row(collection: "keyjoin", id: id, seq: seq, device: device, fields: fields, times: times, deletedAt: deletedAt))
    }
    if change["delete"] != nil {
      guard let open else { return nil }
      if !asker && open.fields["by"] as? String != device { return "invalid" }
      write([:], [:], now)
      return nil
    }
    let set = (change["set"] as? [String: [Any]]) ?? [:]
    let named = Set(set.keys)
    func value(_ f: String) -> Any? { set[f]?.first }
    func time(_ f: String) -> Double { (set[f]?[1] as? NSNumber)?.doubleValue ?? 0 }
    func same(_ a: Any?, _ b: Any?) -> Bool { Self.jsonValuesEqual(a, b) }
    if change["create"] as? Bool == true {
      guard asker, named.isSubset(of: ["name", "commit", "made"]), value("commit") is String else { return "invalid" }
      joinTimes = joinTimes.filter { $0 > now - 3_600_000 }
      guard joinTimes.count < 5 else { return "limited" }
      joinTimes.append(now)
      var fields: [String: Any] = ["opened": now], times: [String: Double] = ["opened": now]
      for f in named { fields[f] = value(f); times[f] = time(f) }
      write(fields, times, nil)
      return nil
    }
    guard let open, let opened = open.fields["opened"] as? Double, now <= opened + 15 * 60 * 1000 else { return "stale" }
    if asker {
      guard named.isSubset(of: ["pub", "nonce"]), open.fields["answer"] is String else { return "invalid" }
      if open.fields["pub"] is String, named.contains(where: { !same(open.fields[$0], value($0)) }) { return "invalid" }
    } else {
      guard named.isSubset(of: ["answer", "by", "byName", "sealed", "refused"]) else { return "invalid" }
      if !(open.fields["answer"] is String) {
        guard value("answer") is String, value("by") as? String == device, !named.contains("sealed"), !named.contains("refused") else { return "invalid" }
      } else {
        guard open.fields["by"] as? String == device else { return "stale" }
        if named.contains(where: { ($0 == "answer" || $0 == "by") && !same(open.fields[$0], value($0)) }) { return "invalid" }
      }
      if named.contains("sealed"), !(open.fields["pub"] is String) { return "invalid" }
    }
    var fields = open.fields, times = open.times, changed = false
    for f in named where !same(fields[f], value(f)) {
      fields[f] = value(f)
      times[f] = time(f)
      changed = true
    }
    if changed { write(fields, times, nil) }
    return nil
  }

  func lines(_ request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, any Error>) {
    throw DewAPIError.transport("not used")
  }
}

/// Convex's client for the doorbell (`ConvexDoorbell`), in memory: each Mac's subscription, rung by the test as Convex
/// would after a push changed the account's sync row.
@MainActor
final class FakeDoorbells: ConvexDoorbellDriverFactory, @unchecked Sendable {
  final class Driver: ConvexDoorbellDriver {
    var onRing: (@MainActor (ConvexDoorbell.Ring) -> Void)?
    var onSocket: (@MainActor (Bool) -> Void)?
    func connect(deploymentURL: String, onSocketConnectedChange: @escaping @MainActor (Bool) -> Void) {
      onSocket = onSocketConnectedChange
      onSocketConnectedChange(true)
    }
    func subscribe(query: String, token: String, onRing: @escaping @MainActor (ConvexDoorbell.Ring) -> Void,
                   onFailure: @escaping @MainActor (ConvexDoorbell.Failure) -> Void) { self.onRing = onRing }
    func stop() { onRing = nil }
  }

  private(set) var drivers: [Driver] = []
  /// The subscriptions still listening.
  var listening: Int { drivers.filter { $0.onRing != nil }.count }

  func makeDriver() -> any ConvexDoorbellDriver {
    let driver = Driver()
    drivers.append(driver)
    return driver
  }

  /// Every subscription hears the server's sync row, as after a push.
  func ring(_ server: FakeLiveServer) {
    for driver in drivers { driver.onRing?(server.ring) }
  }

  /// Every socket drops, as when the network goes.
  func drop() {
    for driver in drivers { driver.onSocket?(false) }
  }
}

/// A cookie store in memory (the engine's, in the app).
@MainActor
final class FakeCookieStore: LiveCookieStore {
  var cookies: [ProfileKind: [CookieRecord.Key: CookieRecord]] = [:]
  /// Not open in this run (WebKit's before its first page): `cookiesIfOpen` reads nothing until a read opens it.
  var closed = false
  /// Run at each read, before it answers (something that happens while a check reads).
  var duringRead: (() -> Void)?
  /// Awaited at each read before it reads the store (a read held up until the test lets it go).
  var beforeRead: (() async -> Void)?

  func allCookies(profile: ProfileKind) async -> [CookieRecord] {
    closed = false
    await beforeRead?()
    duringRead?()
    return (cookies[profile] ?? [:]).values.filter { !$0.isExpired(at: Date()) }.sorted { $0.name < $1.name }
  }

  /// Its reads fail (`cookiesIfOpen` answers nil, as Chromium's does when its read didn't answer).
  var readFails = false

  func cookiesIfOpen(profile: ProfileKind) async -> [CookieRecord]? { closed || readFails ? nil : await allCookies(profile: profile) }

  /// Run after each cookie a write stores, before the next (something that happens while a slow write goes on).
  var afterEachWrite: (() async -> Void)?

  /// Each cookie a write stored, in order.
  private(set) var writes: [CookieRecord.Key] = []

  func importCookies(_ list: [CookieRecord], profile: ProfileKind) async -> Int {
    for c in list {
      if c.isExpired(at: Date()) { cookies[profile]?[c.key] = nil } else { cookies[profile, default: [:]][c.key] = c }
      writes.append(c.key)
      await afterEachWrite?()
    }
    return list.count
  }

  /// What a flush answers: `.onDisk` writes the store to disk; `.failed` writes nothing; `.noFlush` (a WebKit with no
  /// flush) writes nothing now, as WebKit writes it on its own later.
  var flush = CookieFlushResult.onDisk
  /// The store as its disk has it (`markOnDisk`, a confirmed flush): a kill (`kill`) brings it back to that.
  private var onDisk: [ProfileKind: [CookieRecord.Key: CookieRecord]] = [:]

  /// Run as a flush starts, before it answers (a slow one waits here).
  var duringFlush: (() async -> Void)?

  func flushCookies(profile: ProfileKind) async -> CookieFlushResult {
    await duringFlush?()
    if flush == .onDisk { onDisk[profile] = cookies[profile] }
    return flush
  }

  /// Everything the store has now is on disk.
  func markOnDisk() { onDisk = cookies }

  /// The app was killed: what no flush wrote to disk is gone.
  func kill() { cookies = onDisk }

  func set(_ name: String, _ value: String, domain: String, profile: ProfileKind = .shared) {
    let c = CookieRecord(domain: domain, name: name, path: "/", value: value, isSecure: true, expiresDate: Date().addingTimeInterval(86_400 * 30))
    cookies[profile, default: [:]][c.key] = c
  }

  func value(_ name: String, profile: ProfileKind = .shared) -> String? { cookies[profile]?.values.first { $0.name == name }?.value }
}

/// A Mac for live sync tests: its own database (session store, history), library, backend (signed in), preferences,
/// cookies and live sync, on a shared `FakeLiveServer`, with a clock the test moves.
@MainActor
final class LiveMac {
  let deviceID: String
  let database: AppDatabase
  private(set) var library: BrowserLibrary
  private(set) var session: SessionStore
  let history: HistoryStore
  let backend: DewBackend
  let sync: SyncService
  let preferences: Preferences
  /// Its `commands.json` (kept across relaunches), and the shortcuts built from it.
  var commandsFile: any CommandSettingsPersistence = InMemorySettingsPersistence()
  private(set) var shortcuts: ShortcutStore!
  /// A build from before the command settings synced: live sync has no store for them, nor knows the records
  /// `v9-command-settings` and the migrations after it apply again (`AppDatabase.learnedRecordSets`). `relaunch` to switch.
  var olderBuild = false
  /// A build that syncs the pictures picked as workspace icons (`relaunch` to switch), kept in this Mac's `iconsFolder`.
  var syncsIconPictures = true { didSet { useIconPictures() } }
  private let dataFolder = FileManager.default.temporaryDirectory.appendingPathComponent("live-mac-\(UUID().uuidString)", isDirectory: true)
  var iconsFolder: URL { WorkspaceIconFiles.directory(in: dataFolder) }
  /// The account's settings on this Mac (preferences, tips).
  let defaults: UserDefaults
  private(set) var tips: Tips
  /// The engine's cookies (`cookieStore:` in `init`: another Mac's store, to share one).
  let cookieStore: FakeCookieStore
  /// WebKit pages' cookies beside Chromium's (`webKitStore:` in `init`), and the engine each site opens in here (by
  /// site; Chromium when absent).
  let webKitStore: FakeCookieStore?
  var opensIn: [String: PageEngine] = [:]
  /// The profiles with a WebKit page open (`LiveCookies.webKitPageOpen`).
  var webKitPages: Set<ProfileKind> = []
  /// Whether each profile's WebKit store may hold something unsent, in the account's settings as in the app (a new one
  /// at each relaunch, from what was saved).
  var cookieNote: WebKitCookieNote? { live.cookies?.note }
  /// The cookie marks of a Mac with a WebKit store (the account's settings, as in the app).
  var cookieMarks: [String: LiveCookieJars] { live.cookies?.marks?.marks ?? [:] }
  var cookieMarksSeeded: Bool { live.cookies?.marks?.seeded ?? false }
  /// `LiveCookies.leads` by site (none: `opensIn`'s).
  var leads: [String: PageEngine] = [:]
  private(set) var live: LiveSyncService
  let server: FakeLiveServer
  var clock: Double
  var loaded: Set<UUID> = []
  /// Set on every live sync this Mac makes (now and after a relaunch), before it runs.
  var configureLive: ((LiveSyncService) -> Void)? { didSet { configureLive?(live) } }
  /// Its engine's extensions and Dew's model of them (`useExtensions`), kept across relaunches (`extensions.json` and
  /// the engine's profile are this Mac's).
  private(set) var extensionsController: MockExtensionsController?
  private(set) var extensions: ExtensionsModel?
  let extensionsFile = InMemoryExtensionSettingsPersistence()
  /// A build from before the extensions synced: live sync has no model for them (`relaunch` to switch).
  var extensionsOlderBuild = false
  /// How many of `AppDatabase.learnedRecordSets` its build knows, when not all (`relaunch` to switch).
  var learnedRecords: Int?

  /// `newHere`: the account hasn't been used on this Mac before (its tips note when it arrived: `Tips`).
  init(_ deviceID: String, server: FakeLiveServer, clock: Double = 1_793_000_000, library: BrowserLibrary = BrowserLibrary(),
       newHere: Bool = false, cookieStore: FakeCookieStore = FakeCookieStore(), webKitStore: FakeCookieStore? = nil) async {
    self.deviceID = deviceID
    self.cookieStore = cookieStore
    self.webKitStore = webKitStore
    self.server = server
    self.library = library
    self.clock = clock
    database = try! AppDatabase.inMemory()
    session = SessionStore(database: database, library: library)
    history = HistoryStore(database: database)
    let config = DewBackendConfig.custom(api: URL(string: "https://api.test")!, deviceID: deviceID, deviceName: "Mac \(deviceID)")
    let defaults = SyncFixtures.defaults()
    self.defaults = defaults
    let preferences = Preferences(defaults: defaults)
    self.preferences = preferences
    tips = Tips(defaults: defaults, isOn: { preferences.enableNudges }, newHere: newHere, now: Date(timeIntervalSince1970: clock))
    backend = DewBackend(config: config, transport: server, tokenStore: MemoryDewTokenStore(), defaults: defaults)
    await backend.account.signIn(email: "tester@example.com")
    await backend.account.submitCode("123456")
    SyncService.store([.session, .cookies], in: defaults)
    defaults.set(FakeLiveServer.accountID.uuidString, forKey: SyncService.Keys.autoSyncAccount)
    sync = SyncService(backend: backend, defaults: defaults, modals: nil)
    let shortcuts = ShortcutStore(settings: CommandSettingsStore(persistence: commandsFile), remappableOrder: CommandRegistry.standard.remappableOrder)
    self.shortcuts = shortcuts
    live = LiveSyncService(backend: backend, sources: LiveSyncSources(library: library, preferences: preferences,
                                                                      dewAgent: backend.dewAgentSettings, shortcuts: shortcuts,
                                                                      tips: tips),
                           session: session, history: history)
    configure(live)
    useIconPictures()
  }

  deinit { try? FileManager.default.removeItem(at: dataFolder) }

  private func useIconPictures() {
    library.workspaceIconPictures = syncsIconPictures ? WorkspaceIconPictures(dataDirectory: dataFolder) : nil
  }

  private func makeLive() -> LiveSyncService {
    shortcuts = ShortcutStore(settings: CommandSettingsStore(persistence: commandsFile), remappableOrder: CommandRegistry.standard.remappableOrder)
    let live = LiveSyncService(backend: backend, sources: LiveSyncSources(library: library, preferences: preferences,
                                                                           dewAgent: backend.dewAgentSettings, shortcuts: olderBuild ? nil : shortcuts,
                                                                           tips: tips),
                               session: session, history: history)
    configure(live)
    return live
  }

  private func configure(_ live: LiveSyncService) {
    live.sync = sync
    sync.live = live
    if let webKitStore {
      let cookies = LiveCookies(stores: [.chromium: cookieStore, .webkit: webKitStore])
      cookies.opensIn = { [weak self] _, site in self?.opensIn[site] ?? .chromium }
      cookies.leads = { [weak self] _, site in self?.leads[site] }
      // The marks where the app keeps them: the account's settings.
      cookies.marks = AccountCookieMarks(defaults: defaults)
      cookies.note = WebKitCookieNote(defaults: defaults)
      cookies.webKitPageOpen = { [weak self] profile in self?.webKitPages.contains(profile.engineProfile) ?? false }
      live.cookies = cookies
    } else {
      live.cookies = LiveCookies(store: cookieStore)
    }
    live.usesDoorbell = false
    if olderBuild { live.learnedRecords = AppDatabase.learnedRecordSets.firstIndex(of: AppDatabase.commandRecordKeys)! }
    if let learnedRecords { live.learnedRecords = learnedRecords }
    // Only the test's own rounds sync.
    live.pollInterval = .seconds(3600)
    live.urgentDelay = .seconds(3600)
    live.ambientDelay = .seconds(3600)
    live.cookieInterval = .seconds(3600)
    live.isLoaded = { [weak self] tab in self?.loaded.contains(tab.id) ?? false }
    live.now = { [weak self] in Date(timeIntervalSince1970: self?.clock ?? 0) }
    if let extensions, !extensionsOlderBuild { live.attachExtensions(extensions) }
    configureLive?(live)
  }

  /// This Mac has extensions (its engine lists `installed`), and live sync carries them. Before `start`.
  func useExtensions(_ installed: [ExtensionInfo] = []) {
    let controller = MockExtensionsController(sample: false)
    controller.installed = installed
    extensionsController = controller
    // Its profiles' states are the library's: the one this Mac has now, a relaunch's too.
    let model = ExtensionsModel(controller: controller, persistence: extensionsFile, host: CurrentLibraryHost { [unowned self] in self.library })
    model.uninstallPollDelay = .zero
    extensions = model
    observeExtensionStates(model)
    if !extensionsOlderBuild { live.attachExtensions(model) }
  }

  /// As the app's `ExtensionsSystem.observeStates`: states changed outside the model (a profile made or deleted) reach
  /// the account's records. The library's of this launch; a relaunch watches its own.
  private func observeExtensionStates(_ model: ExtensionsModel) {
    let launch = library
    withObservationTracking { _ = launch.extensionStates } onChange: { [weak self, weak model] in
      Task { @MainActor in
        guard let self, let model, self.extensions === model, self.library === launch else { return }
        if self.followsExtensionStates { model.statesDidChange() }
        self.observeExtensionStates(model)
      }
    }
  }

  /// False: states changed from now until the next relaunch are as an earlier build left them (nothing follows them).
  var followsExtensionStates = true

  /// A Web Store extension as the engine lists it.
  static func storeExtension(_ id: String, _ name: String, unpacked: Bool = false) -> ExtensionInfo {
    ExtensionInfo(id: id, name: name, version: "1.0", description: "", isEnabled: true, iconPNG: nil, hasPopup: false, optionsURL: nil,
                  homepageURL: nil, isUnpacked: unpacked, permissions: [])
  }

  /// Installs `id` as the engine would (the person's own install, or the store's for a synced one).
  func install(_ id: String, _ name: String) {
    extensionsController?.installed.append(Self.storeExtension(id, name))
    extensions?.reloadInstalled()
  }

  /// The store installs what the account has and this Mac hasn't (`ExtensionsSystem.installSyncedExtensions`).
  func installWanted() {
    guard let model = extensions else { return }
    for id in model.syncedInstallsWanted { install(id, model.settings.account[id]?.name ?? id) }
  }

  /// Waits for the uninstalls another Mac's sync started here.
  func finishSyncedUninstalls() async { await extensions?.syncedUninstall?.value }

  /// Turns live sync on and waits for its first sync.
  func start() async throws {
    live.refresh()
    XCTAssertTrue(live.isActive)
    try await settle()
    await live.syncNow()
    try await settle()
    await session.waitForWrites()
  }

  /// Tips read again from the account's settings (the next launch's), before `relaunch`.
  func reloadTips(newHere: Bool = false) {
    tips = Tips(defaults: defaults, isOn: { [preferences] in preferences.enableNudges }, newHere: newHere,
                now: Date(timeIntervalSince1970: clock))
  }

  /// Quits and launches again: the library and live sync's state come back from the database.
  func relaunch(autoSync: AutoSyncOptions = [.session, .cookies]) async throws {
    live.refresh()
    session.flushSynchronously()
    await session.waitForWrites()
    // A quit ends the process: unlike turning sync off, it takes no request back (`LiveKeyRequests.withdrawal`).
    live.keyRequests.reset()
    sync.setAutoSync([], showNotification: false)
    live.refresh()
    library = try SessionStore.loadLibrary(from: database, holdUnreadInLedger: true)
    // As the app does once it knows which Mac this is (`installBackend`).
    library.settleInterruptedReplies(thisMac: deviceID)
    useIconPictures()
    session = SessionStore(database: database, library: library)
    session.startAutosave()
    followsExtensionStates = true
    if let extensions { observeExtensionStates(extensions) }
    live = makeLive()
    sync.setAutoSync(autoSync, showNotification: false)
    try await settle()
  }

  /// Moves the clock on, writes what changed (the session store's write-behind), syncs, and waits until nothing runs.
  func round(after seconds: Double = 1) async throws {
    clock += seconds
    session.flush()
    try await settle()
    await live.syncNow()
    try await settle()
    await session.waitForWrites()
  }

  func settle() async throws {
    await live.waitUntilSettled()
    // A picked picture goes up once its small copy is made.
    if let pictures = library.workspaceIconPictures, pictures.isMaking {
      await pictures.finishMaking()
      session.flush()
      await live.waitUntilSettled()
    }
  }

  func workspace(_ title: String) -> Workspace? { library.workspaces.first { $0.title == title } }
  func page(_ title: String) -> BrowserTab? { (library.workspaces + library.archivedWorkspaces).flatMap(\.tabs).first { $0.title == title } }
}

extension XCTestCase {
  /// This test's Macs are on a Dew whose format is 1 (`LiveSyncFormat.forTests`): format 1's move, before format 2.
  func onSyncFormat1() {
    LiveSyncFormat.forTests = 1
    addTeardownBlock { LiveSyncFormat.forTests = nil }
  }
}

/// Lets the main actor's ready tasks run, until `done` (work off the main actor included), failing past a bound.
@MainActor
func untilDone(_ done: () -> Bool, _ what: String = "", file: StaticString = #filePath, line: UInt = #line) async {
  for _ in 0..<100_000 where !done() { await Task.yield() }
  if !done() { XCTFail("never: \(what)", file: file, line: line) }
}

/// The quit's time for its cookies (`LiveSyncService.quitSleep`): it runs out when the test says, or when canceled.
@MainActor
final class QuitLimit {
  private var waiting: [CheckedContinuation<Void, Never>] = []
  private var over = false

  func sleep(_: Duration) async {
    await withTaskCancellationHandler {
      await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
        if over { c.resume() } else { waiting.append(c) }
      }
    } onCancel: {
      Task { @MainActor in self.end() }
    }
  }

  func end() {
    over = true
    let ended = waiting
    waiting = []
    for c in ended { c.resume() }
  }
}

/// Something a fake reaches, awaited by the test (`wait`) without a timer.
@MainActor
final class Reached {
  private var waiting: [CheckedContinuation<Void, Never>] = []
  private(set) var reached = false

  func mark() {
    reached = true
    let resumed = waiting
    waiting = []
    for c in resumed { c.resume() }
  }

  func wait() async {
    guard !reached else { return }
    await withCheckedContinuation { waiting.append($0) }
  }
}

/// Holds whatever passes until the test opens it, cancellation or not (a store's read held mid-way).
@MainActor
final class Gate {
  private var waiting: [CheckedContinuation<Void, Never>] = []
  private var isOpen = false
  /// Something is held at the gate.
  let reached = Reached()

  func pass() async {
    reached.mark()
    guard !isOpen else { return }
    await withCheckedContinuation { waiting.append($0) }
  }

  func open() {
    isOpen = true
    let held = waiting
    waiting = []
    for c in held { c.resume() }
  }

  /// The next read of `store` is held here; later ones aren't.
  func holdNextRead(of store: FakeCookieStore) {
    store.beforeRead = { [weak store] in
      store?.beforeRead = nil
      await self.pass()
    }
  }
}

/// Whether `task` ends while the main actor gives everything else queued its turn, up to `turns` times: work that must
/// end makes the test fail, not hang, when it doesn't. No timer.
@MainActor
func ends(_ task: Task<Void, Never>, turns: Int = 100_000) async -> Bool {
  var done = false
  Task { @MainActor in
    await task.value
    done = true
  }
  var left = turns
  while !done, left > 0 {
    await Task.yield()
    left -= 1
  }
  return done
}

/// The extensions' host (`ExtensionProfilesHost`) of a `LiveMac`: whichever library it has now (a relaunch loads another).
@MainActor
final class CurrentLibraryHost: ExtensionProfilesHost {
  private let library: () -> BrowserLibrary
  init(_ library: @escaping () -> BrowserLibrary) { self.library = library }
  var extensionStates: ExtensionProfileStates {
    get { library().extensionStates }
    set { library().extensionStates = newValue }
  }
  var extensionProfileIDs: [UUID] { library().extensionProfileIDs }
  var extensionDeletedProfileIDs: Set<UUID> { library().extensionDeletedProfileIDs }
  func extensionProfileID(ofWorkspace id: UUID) -> UUID? { library().extensionProfileID(ofWorkspace: id) }
}
