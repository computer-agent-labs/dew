#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import CommonCrypto
import CryptoKit
import Foundation
import Security

/// A throwaway Bitwarden-compatible server (Vaultwarden) for a test: on 127.0.0.1 only, its data in a fresh folder,
/// stopped and deleted with the test. Its account and login are random and live only in memory: nothing about them goes
/// into the log (a test logs counts and outcomes only). The binary is the one `DEW_E2E_VAULTWARDEN` names; without one the
/// test skips.
@MainActor final class E2EVaultwarden {
  let base: URL
  private let process: Process
  private let folder: URL
  /// Requests the server saw for a sign-in's token (`/identity/connect/token`), counted from its log.
  private let logFile: URL

  struct Failure: Error, CustomStringConvertible { let description: String }

  /// A random account: its address, password and keys, in memory only.
  struct Account {
    let email: String
    let password: String
    let userKey: Data
    let token: String
  }

  static var binary: URL? {
    guard let given = ProcessInfo.processInfo.environment["DEW_E2E_VAULTWARDEN"], !given.isEmpty else { return nil }
    return URL(fileURLWithPath: given)
  }

  static func start(_ ctx: E2EContext) async throws -> E2EVaultwarden {
    guard let binary, FileManager.default.isExecutableFile(atPath: binary.path) else { try ctx.skip("no Vaultwarden build named (DEW_E2E_VAULTWARDEN)") }
    let folder = FileManager.default.temporaryDirectory.appending(path: "e2e-vault-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let port = try freePort()
    // Over HTTPS when the run gives a throwaway certificate (Bitwarden's clients refuse a plain-http server, even on
    // localhost): `DEW_E2E_VAULT_CERT` and `DEW_E2E_VAULT_KEY`, made for this run, whose key alone the engine trusts.
    let env = ProcessInfo.processInfo.environment
    let tls = env["DEW_E2E_VAULT_CERT"].flatMap { cert in env["DEW_E2E_VAULT_KEY"].map { (cert, $0) } }
    let base = try ctx.unwrap(URL(string: tls == nil ? "http://127.0.0.1:\(port)" : "https://localhost:\(port)"), "the server's address")
    let process = Process()
    process.executableURL = binary
    process.currentDirectoryURL = folder
    let logFile = folder.appending(path: "server.log")
    process.environment = [
      "ROCKET_ADDRESS": "127.0.0.1", "ROCKET_PORT": "\(port)", "DOMAIN": base.absoluteString,
      "DATA_FOLDER": folder.appending(path: "data").path, "SIGNUPS_ALLOWED": "true", "WEB_VAULT_ENABLED": "false",
      "WEBSOCKET_ENABLED": "false", "DISABLE_ICON_DOWNLOAD": "true", "ICON_SERVICE": "internal", "SENDS_ALLOWED": "false",
      "LOG_FILE": logFile.path, "LOG_LEVEL": "info", "EXTENDED_LOGGING": "true", "USE_SYSLOG": "false",
      "PATH": "/usr/bin:/bin",
    ]
    if let (cert, key) = tls { process.environment?["ROCKET_TLS"] = "{certs=\"\(cert)\",key=\"\(key)\"}" }
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    let server = E2EVaultwarden(base: base, process: process, folder: folder, logFile: logFile)
    ctx.onCleanup { server.stop() }
    try await ctx.waitUntil("the local vault server", timeout: 30) {
      (try? await server.session.data(from: base.appending(path: "alive")))?.1 is HTTPURLResponse
    }
    return server
  }

  /// The helper's own requests: the run's throwaway certificate taken for the local server, and nothing else.
  let session = URLSession(configuration: .ephemeral, delegate: LocalTrust(), delegateQueue: nil)

  private final class LocalTrust: NSObject, URLSessionDelegate {
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
      let space = challenge.protectionSpace
      guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust, ["localhost", "127.0.0.1"].contains(space.host),
            let trust = space.serverTrust else { return (.performDefaultHandling, nil) }
      return (.useCredential, URLCredential(trust: trust))
    }
  }

  private init(base: URL, process: Process, folder: URL, logFile: URL) {
    self.base = base
    self.process = process
    self.folder = folder
    self.logFile = logFile
  }

  func stop() {
    if process.isRunning { process.terminate() }
    process.waitUntilExit()
    try? FileManager.default.removeItem(at: folder)
  }

  /// Every request the server answered (method, path without its query, status; from its own log): what a client asked.
  var answers: [String] {
    let text = (try? String(contentsOf: logFile, encoding: .utf8)) ?? ""
    return text.components(separatedBy: "\n").compactMap { line in
      guard let range = line.range(of: #"(GET|POST|PUT|DELETE|OPTIONS) /[^ ?]*"#, options: .regularExpression),
            let status = line.range(of: #"=> \d{3}"#, options: .regularExpression) else { return nil }
      return "\(line[range]) \(line[status])"
    }
  }

  /// Sign-ins the server answered with a token (password grants), from its own log.
  var tokenAnswers: Int { answers.filter { $0.hasPrefix("POST /identity/connect/token => 200") }.count }

  /// Vault fetches the server answered (a client's sync: its items), from its own log.
  var syncAnswers: Int { answers.filter { $0.hasPrefix("GET /api/sync => 200") }.count }

  // MARK: Account and login

  /// A random account, registered and signed in through the server's API (as Bitwarden's clients derive its keys).
  func makeAccount() async throws -> Account {
    let email = "dew-\(UUID().uuidString.prefix(8).lowercased())@example.test"
    let password = Self.random(24).base64EncodedString()
    let iterations = 600_000
    let masterKey = try Self.pbkdf2(Data(password.utf8), salt: Data(email.utf8), rounds: iterations)
    let hash = try Self.pbkdf2(masterKey, salt: Data(password.utf8), rounds: 1).base64EncodedString()
    let stretched = Self.stretch(masterKey)
    let userKey = Self.random(64)
    let protectedKey = try Self.encString(userKey, key: stretched)
    let (publicKey, privateKey) = try Self.rsaKeys()
    // Vaultwarden's sign-up: a token for the address (given back at once when it sends no mail), then the account.
    let (asked, token) = try await send("POST", "identity/accounts/register/send-verification-email", json: ["email": email, "name": "Dew test"])
    let verification = token.trimmingCharacters(in: CharacterSet(charactersIn: "\" \n"))
    guard (200..<300).contains(asked), !verification.isEmpty else {
      throw Failure(description: "the local server gave no sign-up token (\(asked))")
    }
    let body: [String: Any] = [
      "email": email, "emailVerificationToken": verification, "masterPasswordHash": hash, "masterPasswordHint": NSNull(),
      "userSymmetricKey": protectedKey, "kdf": 0, "kdfIterations": iterations,
      "userAsymmetricKeys": ["publicKey": publicKey.base64EncodedString(), "encryptedPrivateKey": try Self.encString(privateKey, key: userKey)],
    ]
    let (status, text) = try await send("POST", "identity/accounts/register/finish", json: body)
    guard (200..<300).contains(status) else { throw Failure(description: "the local server refused the account (\(status) \(text.prefix(200)))") }
    let form = [
      "grant_type": "password", "username": email, "password": hash, "scope": "api offline_access", "client_id": "cli",
      "deviceType": "8", "deviceIdentifier": UUID().uuidString, "deviceName": "dew-e2e",
    ]
    let (signedIn, answer) = try await send("POST", "identity/connect/token", form: form)
    guard signedIn == 200, let token = (try? JSONSerialization.jsonObject(with: Data(answer.utf8)) as? [String: Any])?["access_token"] as? String else {
      throw Failure(description: "the local server didn't sign the account in (\(signedIn))")
    }
    return Account(email: email, password: password, userKey: userKey, token: token)
  }

  /// A login item in the account's vault, its fields encrypted with the account's key.
  func addLogin(_ account: Account, name: String, username: String, password: String, uri: String) async throws {
    let enc = { (text: String) throws -> String in try Self.encString(Data(text.utf8), key: account.userKey) }
    let body: [String: Any] = [
      "type": 1, "name": try enc(name), "encryptedFor": try Self.subject(account.token), "notes": NSNull(), "favorite": false, "organizationId": NSNull(), "folderId": NSNull(),
      "login": ["username": try enc(username), "password": try enc(password), "uris": [["uri": try enc(uri), "match": NSNull()]]],
    ]
    let (status, text) = try await send("POST", "api/ciphers", json: body, token: account.token)
    guard (200..<300).contains(status) else { throw Failure(description: "the local server refused the login (\(status) \(text.prefix(200)))") }
  }

  private func send(_ method: String, _ path: String, json: [String: Any]? = nil, form: [String: String]? = nil,
                    token: String? = nil) async throws -> (Int, String) {
    var request = URLRequest(url: base.appending(path: path))
    request.httpMethod = method
    if let json {
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      request.httpBody = try JSONSerialization.data(withJSONObject: json)
    }
    if let form {
      request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
      var allowed = CharacterSet.alphanumerics
      allowed.insert(charactersIn: "-._~")
      request.httpBody = Data(form.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }.joined(separator: "&").utf8)
    }
    if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
    let (data, response) = try await session.data(for: request)
    return ((response as? HTTPURLResponse)?.statusCode ?? 0, String(decoding: data, as: UTF8.self))
  }

  /// The user id an access token is for (its JWT's `sub`).
  private static func subject(_ token: String) throws -> String {
    let parts = token.split(separator: ".")
    guard parts.count >= 2 else { throw Failure(description: "an access token that isn't a JWT") }
    var payload = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    while payload.count % 4 != 0 { payload += "=" }
    guard let data = Data(base64Encoded: payload), let claims = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let sub = claims["sub"] as? String else { throw Failure(description: "an access token with no subject") }
    return sub
  }

  // MARK: Bitwarden's key scheme

  private static func random(_ count: Int) -> Data {
    var bytes = [UInt8](repeating: 0, count: count)
    _ = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
    return Data(bytes)
  }

  private static func pbkdf2(_ password: Data, salt: Data, rounds: Int) throws -> Data {
    var out = [UInt8](repeating: 0, count: 32)
    let status = password.withUnsafeBytes { p in
      salt.withUnsafeBytes { s in
        CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), p.baseAddress?.assumingMemoryBound(to: CChar.self), password.count,
                             s.baseAddress?.assumingMemoryBound(to: UInt8.self), salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                             UInt32(rounds), &out, out.count)
      }
    }
    guard status == kCCSuccess else { throw Failure(description: "PBKDF2 failed") }
    return Data(out)
  }

  /// The master key stretched to an encryption key and a MAC key (HKDF-Expand, "enc" and "mac").
  private static func stretch(_ key: Data) -> Data {
    let prk = SymmetricKey(data: key)
    let enc = HKDF<SHA256>.expand(pseudoRandomKey: prk, info: Data("enc".utf8), outputByteCount: 32)
    let mac = HKDF<SHA256>.expand(pseudoRandomKey: prk, info: Data("mac".utf8), outputByteCount: 32)
    return enc.withUnsafeBytes { Data($0) } + mac.withUnsafeBytes { Data($0) }
  }

  /// Type 2 (AES-256-CBC with HMAC-SHA256): "2.iv|data|mac", `key` being 32 bytes of encryption key and 32 of MAC key.
  private static func encString(_ plain: Data, key: Data) throws -> String {
    let encKey = key.prefix(32), macKey = key.suffix(32)
    let iv = random(16)
    var out = [UInt8](repeating: 0, count: plain.count + kCCBlockSizeAES128)
    var written = 0
    let status = plain.withUnsafeBytes { p in
      encKey.withUnsafeBytes { k in
        iv.withUnsafeBytes { v in
          CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding), k.baseAddress, encKey.count,
                  v.baseAddress, p.baseAddress, plain.count, &out, out.count, &written)
        }
      }
    }
    guard status == kCCSuccess else { throw Failure(description: "AES failed") }
    let cipher = Data(out.prefix(written))
    let mac = Data(HMAC<SHA256>.authenticationCode(for: iv + cipher, using: SymmetricKey(data: macKey)))
    return "2.\(iv.base64EncodedString())|\(cipher.base64EncodedString())|\(mac.base64EncodedString())"
  }

  /// An RSA-2048 key pair: the public key as SPKI DER, the private key as PKCS#8 DER (Bitwarden's forms).
  private static func rsaKeys() throws -> (Data, Data) {
    var error: Unmanaged<CFError>?
    let attributes: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits as String: 2048]
    guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, &error), let pub = SecKeyCopyPublicKey(key),
          let pkcs1Private = SecKeyCopyExternalRepresentation(key, &error) as Data?,
          let pkcs1Public = SecKeyCopyExternalRepresentation(pub, &error) as Data? else {
      throw Failure(description: "no RSA key")
    }
    let algorithm = Data([0x30, 0x0D, 0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01, 0x05, 0x00])
    let spki = der(0x30, algorithm + der(0x03, Data([0x00]) + pkcs1Public))
    let pkcs8 = der(0x30, Data([0x02, 0x01, 0x00]) + algorithm + der(0x04, pkcs1Private))
    return (spki, pkcs8)
  }

  private static func der(_ tag: UInt8, _ content: Data) -> Data {
    var length = Data()
    if content.count < 0x80 {
      length.append(UInt8(content.count))
    } else {
      var n = content.count
      var bytes: [UInt8] = []
      while n > 0 { bytes.insert(UInt8(n & 0xFF), at: 0); n >>= 8 }
      length.append(0x80 | UInt8(bytes.count))
      length.append(contentsOf: bytes)
    }
    return Data([tag]) + length + content
  }

  private static func freePort() throws -> Int {
    let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
    guard socket >= 0 else { throw Failure(description: "no socket") }
    defer { close(socket) }
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    address.sin_port = 0
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    let bound = withUnsafeMutablePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socket, $0, length) == 0 && getsockname(socket, $0, &length) == 0 }
    }
    guard bound else { throw Failure(description: "no free port") }
    return Int(UInt16(bigEndian: address.sin_port))
  }
}
