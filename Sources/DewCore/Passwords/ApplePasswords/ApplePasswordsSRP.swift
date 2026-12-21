import BigInt
import CryptoKit
import Foundation

/// Pairing with Apple's Passwords helper: SRP-6a, the client's side, in the form the helper uses. The 6-digit code macOS
/// shows is the password; the session key that comes out encrypts every later message (`ApplePasswordsSession`).
///
/// The form: RFC 5054's 3072-bit group, g = 5, SHA-256, and
/// - k = H(N | PAD(g)), u = H(PAD(A) | PAD(B)), x = H(s | H(I ":" P)), S = (B - k·g^x)^(a + u·x) mod N: RFC 5054's.
/// - K = H(S), S in its shortest big-endian bytes.
/// - M = H(H(N) xor H(PAD(g)) | H(I) | s | A | B | K). RFC 2945's M hashes g unpadded; the helper's hashes it padded to
///   N's length, as k does.
/// - The helper's answer HAMK = H(A | M | K).
/// - s, A, B and K go into the hashes in their shortest big-endian bytes (a leading zero byte dropped), as they go into
///   the helper's messages as numbers.
/// I is the session's TID: 16 random bytes, base64.
///
/// Not constant-time: BigInt's arithmetic takes time that depends on its operands. That is acceptable here: everything
/// runs on this Mac between Dew and the helper (no network in between to time it from), the secret exponent and the
/// code are fresh for each pairing and used once, and a code is good for one try (the helper makes a new one).
public struct ApplePasswordsSRP: Sendable {
  public enum Hash: Sendable {
    case sha256
    /// RFC 5054's test vectors use SHA-1.
    case sha1

    func callAsFunction(_ data: Data) -> Data {
      switch self {
      case .sha256: Data(SHA256.hash(data: data))
      case .sha1: Data(Insecure.SHA1.hash(data: data))
      }
    }
  }

  public struct Group: Sendable {
    let N: BigUInt
    let g: BigUInt
    /// N's length in bytes: what PAD() pads to.
    var length: Int { (N.bitWidth + 7) / 8 }

    /// RFC 5054 appendix A's 3072-bit group, g = 5: the helper's.
    public static let rfc5054_3072 = Group(N: BigUInt(hex: """
      FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E088A67CC74020BBEA63B139B22514A08798E3404DDEF9519B3CD3A431B\
      302B0A6DF25F14374FE1356D6D51C245E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7EDEE386BFB5A899FA5AE9F24117C4B1FE6\
      49286651ECE45B3DC2007CB8A163BF0598DA48361C55D39A69163FA8FD24CF5F83655D23DCA3AD961C62F356208552BB9ED529077096966D\
      670C354E4ABC9804F1746C08CA18217C32905E462E36CE3BE39E772C180E86039B2783A2EC07A28FB5C55DF06F4C52C9DE2BCBF695581718\
      3995497CEA956AE515D2261898FA051015728E5A8AAAC42DAD33170D04507A33A85521ABDF1CBA64ECFB850458DBEF0A8AEA71575D060C7D\
      B3970F85A6E1E4C7ABF5AE8CDB0933D71E8C94E04A25619DCEE3D2261AD2EE6BF12FFA06D98A0864D87602733EC86A64521F2B18177B200C\
      BBE117577A615D6C770988C0BAD946E208E24FA074E5AB3143DB5BFCE0FD108E4B82D120A93AD2CAFFFFFFFFFFFFFFFF
      """), g: 5)
    /// RFC 5054 appendix A's 1024-bit group, g = 2: its test vectors' (appendix B).
    public static let rfc5054_1024 = Group(N: BigUInt(hex: """
      EEAF0AB9ADB38DD69C33F80AFA8FC5E86072618775FF3C0B9EA2314C9C256576D674DF7496EA81D3383B4813D692C6E0E0D5D8E250B98BE4\
      8E495C1D6089DAD15DC7D7B46154D6B6CE8EF4AD69B15D4982559B297BCF1885C529F566660E57EC68EDBC3C05726CC02FD4CBF4976EAA9A\
      FD5138FE8376435B9FC61D2FC0EB06E3
      """), g: 2)
  }

  public let group: Group
  public let hash: Hash
  /// I: the session's TID.
  public let username: String
  /// a, the secret exponent: fresh for each pairing.
  let secret: BigUInt
  /// A = g^a mod N, computed once for MSG 0 (`publicKey`) and reused in `steps(...)`.
  private let publicKeyValue: BigUInt

  /// A fresh pairing: a new TID and secret. The defaults are the helper's.
  public static func start(group: Group = .rfc5054_3072, hash: Hash = .sha256) -> Self {
    Self(group: group, hash: hash, username: randomBytes(16).base64EncodedString(), secret: BigUInt(randomBytes(32)))
  }

  init(group: Group, hash: Hash, username: String, secret: BigUInt) {
    self.group = group
    self.hash = hash
    self.username = username
    self.secret = secret
    self.publicKeyValue = group.g.power(secret, modulus: group.N)
  }

  /// A given secret: the tests' fixed vectors.
  init(group: Group, hash: Hash, username: String, secret: Data) {
    self.init(group: group, hash: hash, username: username, secret: BigUInt(secret))
  }

  /// A = g^a mod N, for the first message (MSG 0).
  public var publicKey: Data { publicKeyValue.serialize() }

  public enum Failure: Error, Equatable {
    /// B ≡ 0 mod N (or u = 0): the helper's answer is no good, and pairing stops.
    case badServerKey
  }

  /// What the code gives, from the helper's answer (MSG 1's B and salt): M to send (MSG 2), the session key, and the HAMK
  /// the helper must send back (MSG 3).
  public struct Proof: Sendable {
    public let clientProof: Data
    public let sessionKey: Data
    public let expectedServerProof: Data
  }

  public func proof(code: String, salt: Data, serverPublicKey: Data) throws -> Proof {
    let steps = try steps(code: code, salt: salt, serverPublicKey: serverPublicKey)
    return Proof(clientProof: steps.M, sessionKey: steps.K, expectedServerProof: steps.HAMK)
  }

  /// Every value along the way, big-endian bytes, shortest form: what the tests check against RFC 5054's vectors.
  struct Steps {
    let k, u, x, S, K, M, HAMK: Data
  }

  func steps(code: String, salt: Data, serverPublicKey: Data) throws -> Steps {
    let N = group.N
    let B = BigUInt(serverPublicKey)
    guard B % N != 0 else { throw Failure.badServerKey }
    let A = publicKeyValue
    let u = BigUInt(hash(pad(A) + pad(B)))
    guard u != 0 else { throw Failure.badServerKey }
    let s = BigUInt(salt).serialize()
    let x = BigUInt(hash(s + hash(Data("\(username):\(code)".utf8))))
    let k = BigUInt(hash(N.serialize() + pad(group.g)))
    // (B - k·g^x) mod N, kept non-negative.
    let base = (B + N - (k * group.g.power(x, modulus: N)) % N) % N
    let S = base.power(secret + u * x, modulus: N)
    let K = BigUInt(hash(S.serialize())).serialize()
    let nXorG = Data(zip(hash(N.serialize()), hash(pad(group.g))).map { $0 ^ $1 })
    let M = hash(nXorG + hash(Data(username.utf8)) + s + A.serialize() + B.serialize() + K)
    return Steps(k: k.serialize(), u: u.serialize(), x: x.serialize(), S: S.serialize(), K: K, M: M,
                 HAMK: hash(A.serialize() + M + K))
  }

  /// A number in big-endian bytes, left-padded with zeros to N's length.
  func pad(_ value: BigUInt) -> Data {
    let bytes = value.serialize()
    return Data(count: max(0, group.length - bytes.count)) + bytes
  }

  static func randomBytes(_ count: Int) -> Data {
    var bytes = Data(count: count)
    let status = bytes.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, count, $0.baseAddress!) }
    precondition(status == errSecSuccess, "no random bytes")
    return bytes
  }
}

private extension BigUInt {
  init(hex: String) {
    self.init(hex.filter { !$0.isWhitespace }, radix: 16)!
  }
}
