#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import CryptoKit
import Foundation
import Security

/// Packs an extension directory as a CRX3 file signed with one RSA key (self-tests): a packed install whose updates
/// Chrome checks for new permissions, as it does for Web Store ones. Format: "Cr24", version 3, the header's length,
/// a `CrxFileHeader` protobuf (the key and its signature, `signed_header_data` = `SignedData{crx_id}`), then the zip.
/// The signature is RSA PKCS#1 v1.5 SHA-256 over "CRX3 SignedData\0", the signed data's length (LE32), the signed
/// data and the zip (components/crx_file).
struct SelfTestCRX {
  let privateKey: SecKey
  /// SubjectPublicKeyInfo DER of the key.
  let publicKeyInfo: Data

  init() throws {
    let attributes: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits as String: 2048]
    var error: Unmanaged<CFError>?
    guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, &error), let pub = SecKeyCopyPublicKey(key),
          let pkcs1 = SecKeyCopyExternalRepresentation(pub, &error) as Data? else {
      throw error?.takeRetainedValue() ?? NSError(domain: "SelfTestCRX", code: 1)
    }
    privateKey = key
    // SEQUENCE { SEQUENCE { rsaEncryption OID, NULL }, BIT STRING { 0, RSAPublicKey } }
    let algorithm = Data([0x30, 0x0d, 0x06, 0x09, 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x01, 0x05, 0x00])
    let bitString = Self.der(0x03, Data([0x00]) + pkcs1)
    publicKeyInfo = Self.der(0x30, algorithm + bitString)
  }

  /// The first 16 bytes of the key's SHA-256: the CRX id, and the extension id in Chrome's a–p letters.
  var crxID: Data { Data(SHA256.hash(data: publicKeyInfo).prefix(16)) }
  var extensionID: String {
    crxID.map { byte in
      String([Character(UnicodeScalar(0x61 + (byte >> 4))), Character(UnicodeScalar(0x61 + (byte & 0x0f)))])
    }.joined()
  }

  /// `files` (relative path → contents) zipped and signed.
  func pack(_ files: [String: Data], scratch: URL) throws -> Data {
    let dir = scratch.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    for (path, data) in files {
      let url = dir.appendingPathComponent(path)
      try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try data.write(to: url)
    }
    let zipURL = scratch.appendingPathComponent("\(UUID().uuidString).zip")
    defer { try? FileManager.default.removeItem(at: zipURL) }
    let zip = Process()
    zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
    zip.arguments = ["-q", "-X", "-r", zipURL.path, "."]
    zip.currentDirectoryURL = dir
    try zip.run()
    zip.waitUntilExit()
    guard zip.terminationStatus == 0 else { throw NSError(domain: "SelfTestCRX", code: Int(zip.terminationStatus)) }
    let archive = try Data(contentsOf: zipURL)

    let signedData = Self.field(1, crxID)
    var message = Data("CRX3 SignedData\u{0}".utf8)
    message.append(Self.le32(UInt32(signedData.count)))
    message.append(signedData)
    message.append(archive)
    var error: Unmanaged<CFError>?
    guard let signature = SecKeyCreateSignature(privateKey, .rsaSignatureMessagePKCS1v15SHA256, message as CFData, &error) as Data? else {
      throw error?.takeRetainedValue() ?? NSError(domain: "SelfTestCRX", code: 2)
    }
    let proof = Self.field(1, publicKeyInfo) + Self.field(2, signature)
    let header = Self.field(2, proof) + Self.field(10000, signedData)
    var crx = Data("Cr24".utf8)
    crx.append(Self.le32(3))
    crx.append(Self.le32(UInt32(header.count)))
    crx.append(header)
    crx.append(archive)
    return crx
  }

  /// "Dew Permissions Probe" (a popup, `storage`, `bookmarks` optional) at `version`, asking for `hosts`, updating from
  /// `updateURL`; and the update manifest offering `version` at `crxURL`.
  /// `icon`: with an icon of its own (a plain square), so Dew's prompts show the extension's picture.
  static func permissionsProbe(version: String, hosts: [String], updateURL: URL, icon: Bool = false) -> [String: Data] {
    var m: [String: Any] = ["manifest_version": 3, "name": "Dew Permissions Probe", "version": version, "update_url": updateURL.absoluteString,
                            "permissions": ["storage"], "host_permissions": hosts, "optional_permissions": ["bookmarks"],
                            "action": ["default_popup": "popup.html", "default_title": "Dew Permissions Probe"]]
    var files = ["popup.html": Data("<!doctype html><title>probe</title><body>Dew Permissions Probe</body>".utf8)]
    if icon {
      m["icons"] = ["128": "icon.png"]
      let image = NSImage(size: NSSize(width: 128, height: 128), flipped: false) { rect in
        NSColor.systemTeal.setFill()
        NSBezierPath(roundedRect: rect.insetBy(dx: 8, dy: 8), xRadius: 24, yRadius: 24).fill()
        return true
      }
      if let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
        files["icon.png"] = png
      }
    }
    files["manifest.json"] = (try? JSONSerialization.data(withJSONObject: m, options: [.sortedKeys])) ?? Data()
    return files
  }

  static func updateManifest(id: String, version: String, crxURL: URL) -> Data {
    Data("""
      <?xml version='1.0' encoding='UTF-8'?>
      <gupdate xmlns='http://www.google.com/update2/response' protocol='2.0'>
        <app appid='\(id)'><updatecheck codebase='\(crxURL.absoluteString)' version='\(version)' /></app>
      </gupdate>
      """.utf8)
  }

  // MARK: Encoding

  private static func le32(_ v: UInt32) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }

  private static func varint(_ value: UInt64) -> Data {
    var v = value
    var out = Data()
    repeat {
      var byte = UInt8(v & 0x7f)
      v >>= 7
      if v != 0 { byte |= 0x80 }
      out.append(byte)
    } while v != 0
    return out
  }

  /// A length-delimited protobuf field.
  private static func field(_ number: UInt64, _ bytes: Data) -> Data {
    varint(number << 3 | 2) + varint(UInt64(bytes.count)) + bytes
  }

  /// A DER element (definite length).
  private static func der(_ tag: UInt8, _ body: Data) -> Data {
    var out = Data([tag])
    if body.count < 0x80 {
      out.append(UInt8(body.count))
    } else {
      var length = body.count
      var bytes: [UInt8] = []
      while length > 0 {
        bytes.insert(UInt8(length & 0xff), at: 0)
        length >>= 8
      }
      out.append(0x80 | UInt8(bytes.count))
      out.append(contentsOf: bytes)
    }
    out.append(body)
    return out
  }
}
