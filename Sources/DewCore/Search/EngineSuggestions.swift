import Foundation

/// A suggestions source that answers for the engine a search goes to (the bar's grey completion). What's typed goes
/// only to that engine's own suggestion service, never to Google unless Google is the engine.
public protocol EngineSuggestionsFetching: SearchSuggestionsFetching {
  func suggestions(for query: String, engine: SearchEngine) async throws -> [String]
}

/// Each engine's own suggestion service, all answering in the OpenSearch shape (`["query", ["s1", "s2", …], …]`):
/// Google, DuckDuckGo, Bing and Ecosia. ChatGPT, Perplexity, a custom engine and the site engines have none: no web
/// suggestions, and nothing is sent.
public struct WebSuggestionsClient: EngineSuggestionsFetching {
  public let loader: any HTTPDataLoading
  public let countryCode: String
  public let language: String

  public init(loader: any HTTPDataLoading = URLSessionLoader(), countryCode: String = GoogleCountryCode.current, language: String = "en") {
    self.loader = loader
    self.countryCode = countryCode
    self.language = language
  }

  /// The engine's suggestion address for `query`, or nil when it has no service.
  public func url(for query: String, engine: SearchEngine) -> URL? {
    let base: String
    var items: [URLQueryItem]
    switch engine {
    case .google:
      return GoogleSuggestionsClient(loader: loader, countryCode: countryCode, language: language).url(for: query)
    case .duckDuckGo:
      base = "https://duckduckgo.com/ac/"
      items = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "type", value: "list")]
    case .bing:
      base = "https://www.bing.com/osjson.aspx"
      items = [URLQueryItem(name: "query", value: query), URLQueryItem(name: "language", value: "\(language)-\(countryCode.uppercased())")]
    case .ecosia:
      base = "https://ac.ecosia.org/autocomplete"
      items = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "type", value: "list")]
    default:
      return nil
    }
    var components = URLComponents(string: base)!
    components.queryItems = items
    return components.url
  }

  public func suggestions(for query: String, engine: SearchEngine) async throws -> [String] {
    guard let url = url(for: query, engine: engine) else { return [] }
    let (data, response) = try await loader.data(from: url)
    if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { throw URLError(.badServerResponse) }
    return try GoogleSuggestionsClient.parse(data)
  }

  /// Without an engine named: none (the bar always names its engine), so nothing goes to a service by default.
  public func suggestions(for query: String) async throws -> [String] { [] }
}
