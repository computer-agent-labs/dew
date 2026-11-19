import Foundation

/// Fetches query completions for the command bar's inline autocomplete.
public protocol SearchSuggestionsFetching: Sendable {
  func suggestions(for query: String) async throws -> [String]
}

/// Injectable HTTP loader (tests use a fake; the app uses `URLSession`).
public protocol HTTPDataLoading: Sendable {
  func data(from url: URL) async throws -> (Data, URLResponse)
}

public struct URLSessionLoader: HTTPDataLoading {
  let session: URLSession
  public init(session: URLSession = .shared) { self.session = session }
  public func data(from url: URL) async throws -> (Data, URLResponse) { try await session.data(from: url) }
}

/// Google Suggest (`client=firefox` → `[query, [suggestions]]`), country from the time zone.
/// Uses HTTPS: App Transport Security would block plain HTTP. `client` names the answer's shape:
/// `output=firefox` alone gets a 400, and the bar then has no Google suggestions.
public struct GoogleSuggestionsClient: SearchSuggestionsFetching {
  public let loader: any HTTPDataLoading
  public let countryCode: String
  public let language: String

  public init(loader: any HTTPDataLoading = URLSessionLoader(), countryCode: String = GoogleCountryCode.current, language: String = "en") {
    self.loader = loader
    self.countryCode = countryCode
    self.language = language
  }

  public func url(for query: String) -> URL {
    var components = URLComponents(string: "https://suggestqueries.google.com/complete/search")!
    components.queryItems = [
      URLQueryItem(name: "client", value: "firefox"),
      URLQueryItem(name: "hl", value: language),
      URLQueryItem(name: "q", value: query),
      URLQueryItem(name: "gl", value: countryCode),
    ]
    return components.url!
  }

  public func suggestions(for query: String) async throws -> [String] {
    let (data, response) = try await loader.data(from: url(for: query))
    if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { throw URLError(.badServerResponse) }
    return try Self.parse(data)
  }

  /// `["query", ["s1", "s2", …], …]`.
  public static func parse(_ data: Data) throws -> [String] {
    guard let array = try JSONSerialization.jsonObject(with: data) as? [Any], array.count >= 2, let suggestions = array[1] as? [String] else {
      throw URLError(.cannotParseResponse)
    }
    return suggestions
  }
}

/// No-op (private workspaces, tests, snapshots).
public struct NoSuggestionsClient: SearchSuggestionsFetching {
  public init() {}
  public func suggestions(for query: String) async throws -> [String] { [] }
}
