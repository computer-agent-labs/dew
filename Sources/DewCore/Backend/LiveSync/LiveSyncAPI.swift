import Foundation

/// Live sync's routes.
extension DewAPIClient {
  /// A page of records: the account's `epoch` and `seq`, the rows after the cursor sent, where the next pull starts, and
  /// the WebSocket doorbell when the deployment has one. `reset`: the cursor sent is older than a delete the server no
  /// longer keeps, so everything is downloaded again from 0.
  public struct LivePage: Decodable, Sendable, Equatable {
    public struct Doorbell: Decodable, Sendable, Equatable {
      public var url: URL
      public var query: String
    }
    public var epoch: Int
    public var seq: Int
    public var records: [LiveRow]
    public var more: Bool
    public var cursor: Int
    public var doorbell: Doorbell?
    public var reset: Bool?
    /// The account is switched on for encrypted sync (the server's `users.encryptedSync`): a Mac makes its key if it
    /// has none.
    public var seal: Bool?
    /// A push's changes the server didn't take: "stale" (a cookie set older than the server's), "too_large", "invalid".
    public var rejected: [Rejected]?
    /// The account is sealed (encrypted sync), its epoch's key there or not yet (after Reset account).
    public var sealed: Bool?

    public struct Rejected: Decodable, Sendable, Equatable {
      public var collection: String?
      public var id: String?
      public var reason: String

      public init(collection: String?, id: String?, reason: String) {
        self.collection = collection
        self.id = id
        self.reason = reason
      }
    }

    public init(epoch: Int, seq: Int, records: [LiveRow], more: Bool, cursor: Int, doorbell: Doorbell? = nil, reset: Bool? = nil,
                rejected: [Rejected]? = nil, sealed: Bool? = nil) {
      self.sealed = sealed
      self.epoch = epoch
      self.seq = seq
      self.records = records
      self.more = more
      self.cursor = cursor
      self.doorbell = doorbell
      self.reset = reset
      self.rejected = rejected
    }
  }

  /// `POST /v1/sync/records {deviceId, epoch, after, changes, format, build, keyId}` → the rows since `after`, after the
  /// merge. A reset account (`409 epoch_changed`) throws `LiveEpochChanged`; an account on a newer sync format, or a
  /// sealed account to a caller that doesn't seal (`426 update_required`), throws `LiveUpdateRequired`.
  /// `keyID`: the account key the push's sealed records are sealed with; in a
  /// sealed epoch the server takes them only under the account's. `sealing`: the caller seals and opens records (the
  /// Mac's `LiveSyncService`, the iOS app's records source), so it sends `sealingHeader`.
  public func pushRecords(_ changes: [LiveChange], deviceID: String, epoch: Int?, after: Int, keyID: String? = nil,
                          sealing: Bool = false, token: String) async throws -> LivePage {
    struct Body: Encodable {
      let deviceId: String; let epoch: Int?; let after: Int; let changes: [LiveChange]; let format: Int; let build: Int?; let keyId: String?
    }
    var r = try json("POST", "/v1/sync/records", token: token, body: Body(deviceId: deviceID, epoch: epoch, after: after, changes: changes,
                                                                             format: LiveSyncFormat.current, build: LiveSyncFormat.build,
                                                                             keyId: keyID))
    if sealing { r.setValue("1", forHTTPHeaderField: Self.sealingHeader) }
    r.timeoutInterval = 60
    do {
      return try Self.decode(LivePage.self, try await send(r))
    } catch DewAPIError.http(status: 409, _) {
      throw LiveEpochChanged()
    } catch DewAPIError.http(status: 426, _) {
      throw LiveUpdateRequired()
    }
  }

  /// `GET /v1/sync/records?after=&limit=&format=`. An account on a newer sync format throws `LiveUpdateRequired`.
  /// `sealing` as for `pushRecords`.
  public func pullRecords(after: Int, limit: Int = 500, sealing: Bool = false, token: String) async throws -> LivePage {
    var components = URLComponents(url: config.api("/v1/sync/records"), resolvingAgainstBaseURL: false)!
    components.queryItems = [URLQueryItem(name: "after", value: String(after)), URLQueryItem(name: "limit", value: String(limit)),
                             URLQueryItem(name: "format", value: String(LiveSyncFormat.current))]
    var r = request("GET", "/v1/sync/records", token: token)
    r.url = components.url
    r.cachePolicy = .reloadIgnoringLocalCacheData
    if sealing { r.setValue("1", forHTTPHeaderField: Self.sealingHeader) }
    do {
      return try Self.decode(LivePage.self, try await send(r))
    } catch DewAPIError.http(status: 426, _) {
      throw LiveUpdateRequired()
    }
  }

  /// The caller seals: the server answers a sealed account's records to a caller without it (an older Dew, the iOS app
  /// until it seals too) with `426 update_required` ("Update Dew to keep syncing.").
  nonisolated static let sealingHeader = "X-Dew-Sealing"
}

/// The format of the records this Dew reads and writes, sent with every
/// push and pull. The account keeps the highest format pushed to it, and refuses a Mac below it (`LiveUpdateRequired`),
/// so a Mac on an older Dew stops syncing instead of writing names a newer one no longer reads. Raise it only with a
/// change of stored names or meanings that an older Dew would get wrong, in the same PR, never for a build alone: Macs on
/// one format sync whatever their builds, nightly and stable alike. A raise locks out every Mac on the account still on
/// an older Dew until it updates.
public enum LiveSyncFormat {
  /// 1: favorites and pinned pages under their names: the `favorite` collection, `pinned` and `pinnedUrl` fields, the
  /// settings and command ids that said locked or applet (`LiveSyncNames`, `LegacyNames`). 0: before.
  public static var current: Int { forTests ?? 1 }
  /// E2E only: this Mac as one on an earlier format (`DewSyncTests`), without a second build.
  nonisolated(unsafe) public static var forTests: Int?

  /// This Dew's build (`CFBundleVersion`), sent so the server knows which builds sync; nil for a build without one.
  public static let build: Int? = (Bundle.main.infoDictionary?["CFBundleVersion"] as? String).flatMap { Int($0) }
}

/// The account syncs with a newer format than this Dew's (`426 update_required`): live sync stops until Dew is updated.
public struct LiveUpdateRequired: LocalizedError, Sendable, Equatable {
  public init() {}
  public var errorDescription: String? { "Your other Macs sync with a newer Dew. Update Dew to keep syncing." }
}

/// The account's live records were reset (`409 epoch_changed`): live sync joins again.
public struct LiveEpochChanged: Error, Sendable, Equatable {
  public init() {}
}
