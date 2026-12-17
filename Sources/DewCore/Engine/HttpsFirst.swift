import Foundation

/// HTTPS-First as Chromium does it on its pages, for the pages it doesn't reach (WebKit's): an http address is tried
/// over https first, and a site whose https address fails is the warning for an insecure site (`LoadError.httpsFirst`)
/// instead of loading over http unasked. The rules are Chromium's own for a profile without HTTPS-Only Mode
/// (HttpsUpgradesInterceptor::MaybeCreateLoader, IsHttpsFirstModeExemptedError), so both engines' pages tell the same
/// sites apart.
public enum HttpsFirst {
  /// Whether a top-level load of `url` with `method` is tried over https first: an http address with a name the
  /// internet answers to, on http's own port, fetched with GET. Not localhost, an address on this network, a one-word
  /// name, a name with no known public suffix (`router.lan`, `nas.home`, `jenkins.corp`: only this network answers to
  /// it, and it can't have a publicly trusted certificate; Chromium's `IsHostnameNonUnique`), or an address with a port
  /// of its own. A public IP address is tried, as Chromium does. The host's own exceptions (Continue to site, HSTS) are
  /// the caller's.
  public static func upgrades(_ url: URL, method: String = "GET") -> Bool {
    guard url.scheme?.lowercased() == "http", method.uppercased() == "GET" else { return false }
    guard var host = url.host(percentEncoded: false)?.lowercased(), !host.isEmpty else { return false }
    if host.hasSuffix(".") { host.removeLast() }
    if let port = url.port, port != 80 { return false }
    if host.isLocalName { return false }
    if let local = isAddressOnThisNetwork(host) { return !local }
    guard host.contains("."), let ascii = PublicSuffixList.asciiHost(host) else { return false }
    return PublicSuffixList.bundled.registrableDomain(of: ascii, requiresKnownSuffix: true) != nil
  }

  /// Whether an https try that failed with `code` (a Chromium net error) is the warning. Chromium keeps a failure that
  /// says nothing about the site (a name that doesn't resolve, the network changing or dropping, an address it can't
  /// reach) as that error's own card, since loading over http would fail the same way.
  public static func warns(afterFailure code: Int) -> Bool {
    !exemptFailures.contains(code)
  }

  /// ERR_NAME_NOT_RESOLVED, ERR_NAME_RESOLUTION_FAILED (net::IsHostnameResolutionError), ERR_NETWORK_CHANGED,
  /// ERR_INTERNET_DISCONNECTED, ERR_ADDRESS_UNREACHABLE.
  static let exemptFailures: Set<Int> = [-105, -137, -21, -106, -109]

  /// For an IP address: whether it's one of this network's (loopback, private, link-local, shared address space,
  /// unique-local), as Chromium's non-unique hosts; nil for a name.
  static func isAddressOnThisNetwork(_ host: String) -> Bool? {
    let bare = host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host
    var v4 = in_addr()
    if bare.withCString({ inet_pton(AF_INET, $0, &v4) }) == 1 {
      let a = UInt32(bigEndian: v4.s_addr)
      let b0 = a >> 24, b1 = (a >> 16) & 0xFF
      return b0 == 0 || b0 == 10 || b0 == 127 || (b0 == 169 && b1 == 254) || (b0 == 172 && (16...31).contains(b1))
        || (b0 == 192 && b1 == 168) || (b0 == 100 && (64...127).contains(b1))
    }
    var v6 = in6_addr()
    if bare.withCString({ inet_pton(AF_INET6, $0, &v6) }) == 1 {
      let bytes = withUnsafeBytes(of: v6) { Array($0) }
      let loopback = bytes.dropLast().allSatisfy { $0 == 0 } && bytes.last == 1
      let unspecified = bytes.allSatisfy { $0 == 0 }
      return loopback || unspecified || bytes[0] & 0xFE == 0xFC || (bytes[0] == 0xFE && bytes[1] & 0xC0 == 0x80)
    }
    return nil
  }
}
