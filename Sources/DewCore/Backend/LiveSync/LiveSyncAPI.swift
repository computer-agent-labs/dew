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
    /// A push's changes the server didn't take: "stale" (a cookie set older than the server's), "too_large", "invalid".
    public var rejected: [Rejected]?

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
                rejected: [Rejected]? = nil) {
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

  /// `POST /v1/sync/records {deviceId, epoch, after, changes}` → the rows since `after`, after the merge. A reset
  /// account (`409 epoch_changed`) throws `LiveEpochChanged`.
  public func pushRecords(_ changes: [LiveChange], deviceID: String, epoch: Int?, after: Int, token: String) async throws -> LivePage {
    struct Body: Encodable { let deviceId: String; let epoch: Int?; let after: Int; let changes: [LiveChange] }
    var r = try json("POST", "/v1/sync/records", token: token, body: Body(deviceId: deviceID, epoch: epoch, after: after, changes: changes))
    r.timeoutInterval = 60
    do {
      return try Self.decode(LivePage.self, try await send(r))
    } catch DewAPIError.http(status: 409, _) {
      throw LiveEpochChanged()
    }
  }

  /// `GET /v1/sync/records?after=&limit=`.
  public func pullRecords(after: Int, limit: Int = 500, token: String) async throws -> LivePage {
    var components = URLComponents(url: config.api("/v1/sync/records"), resolvingAgainstBaseURL: false)!
    components.queryItems = [URLQueryItem(name: "after", value: String(after)), URLQueryItem(name: "limit", value: String(limit))]
    var r = request("GET", "/v1/sync/records", token: token)
    r.url = components.url
    r.cachePolicy = .reloadIgnoringLocalCacheData
    return try Self.decode(LivePage.self, try await send(r))
  }
}

/// The account's live records were reset (`409 epoch_changed`): live sync joins again.
public struct LiveEpochChanged: Error, Sendable, Equatable {
  public init() {}
}
