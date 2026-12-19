import Foundation

/// A pairing with Apple's Passwords helper: the session's TID and the key the pairing made. Kept in memory only: the
/// helper itself keeps it only while it runs (`ApplePasswordsTransport.run`), so a pairing never outlives Dew. In a file
/// of its own because the keeper (`Dew Passwords`) holds it too, built from this and the keeper's own files only; its
/// encryption is the client's (`ApplePasswordsClient.swift`).
public struct ApplePasswordsSession: Equatable, Sendable {
  /// The session's id, which every message carries.
  public let tid: String
  /// K from the pairing: its first 16 bytes are the AES-GCM key.
  public let key: Data

  public init(tid: String, key: Data) {
    self.tid = tid
    self.key = key
  }
}
