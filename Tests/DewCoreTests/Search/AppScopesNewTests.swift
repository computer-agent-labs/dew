import XCTest
@testable import DewCore

/// The second set of web apps with places of their own: their hosts, their places and their searches.
final class AppScopesNewTests: XCTestCase {
  private func place(_ appID: String, _ address: String, _ title: String) -> (kind: String, name: String, url: String)? {
    let url = URL(string: address)!
    guard AppScopes.app(for: url)?.id == appID else { XCTFail("\(address) isn't \(appID)'s"); return nil }
    return AppScopes.scope(for: appID).place(url, title).map { ($0.kind, $0.name, $0.url.absoluteString) }
  }

  func testTheNewAppsAreInTheCatalogWithTheirHosts() {
    for name in ["Paper", "Gamma", "Ploy", "Relume", "Midjourney", "DeepSeek", "Meta AI", "Kimi", "Qwen", "Z.ai", "Character.ai",
                 "Duck.ai", "Venice", "NotebookLM", "Google AI Studio", "Manus", "Genspark", "OpenRouter", "Hugging Face", "LMArena",
                 "Base44", "Cursor", "QuillBot", "TurboScribe", "OpenEvidence", "Suno", "ElevenLabs", "CapCut", "Higgsfield", "Kling",
                 "Magnific", "Picsart", "Photoroom", "remove.bg", "Bookface"] {
      XCTAssertNotNil(FavoriteCatalog.all.first { $0.name == name }, name)
    }
    XCTAssertEqual(AppScopes.app(for: URL(string: "https://notebooklm.google.com/notebook/abc"))?.name, "NotebookLM", "its old host")
    XCTAssertEqual(AppScopes.app(for: URL(string: "https://lmarena.ai/c/1"))?.name, "LMArena")
    XCTAssertEqual(AppScopes.app(for: URL(string: "https://app.paper.design/file/1"))?.name, "Paper")
    XCTAssertEqual(AppScopes.app(for: URL(string: "https://bookface.ycombinator.com/posts/1"))?.name, "Bookface")
    XCTAssertEqual(AppScopes.app(for: URL(string: "https://news.ycombinator.com/item?id=1"))?.name, "Hacker News", "not Bookface")
    XCTAssertEqual(AppScopes.app(for: URL(string: "https://aistudio.google.com/prompts/1"))?.name, "Google AI Studio")
    XCTAssertNil(AppScopes.app(for: URL(string: "https://duckduckgo.com/?q=x")), "the search engine isn't Duck.ai")
    XCTAssertTrue(FavoriteCatalog.Category.allCases.contains(.create))
    XCTAssertEqual(FavoriteCatalog.all.first { $0.name == "Suno" }?.category, .create)
  }

  /// Note-taking and meeting-notes apps have a group of their own; Apple Notes shares iCloud's host by its path.
  func testNotesAndMeetingsApps() {
    for name in ["Granola", "Circleback", "Otter", "Fireflies", "Fathom", "tl;dv", "Read AI", "Tactiq", "Krisp", "Evernote", "Craft",
                 "Apple Notes", "Google Keep", "OneNote", "Bear", "Mem", "Reflect", "Heptabase", "Capacities", "Tana"] {
      XCTAssertEqual(FavoriteCatalog.all.first { $0.name == name }?.category, .notes, name)
    }
    XCTAssertEqual(FavoriteCatalog.Category.notes.title, "Notes & meetings")
    XCTAssertEqual(AppScopes.app(for: URL(string: "https://notes.granola.ai/d/3f2a"))?.name, "Granola")
    XCTAssertEqual(AppScopes.app(for: URL(string: "https://circleback.ai/meetings/1"))?.name, "Circleback")
    XCTAssertEqual(AppScopes.app(for: URL(string: "https://www.icloud.com/notes/0abc"))?.name, "Apple Notes")
    XCTAssertEqual(AppScopes.app(for: URL(string: "https://www.icloud.com/mail"))?.name, "iCloud Mail", "the rest of iCloud stays Mail's")
    XCTAssertEqual(AppScopes.app(for: URL(string: "https://www.onenote.com/notebooks"))?.name, "OneNote", "its old host")
  }

  /// Work apps people talk about most, in the groups they belong to; their own subdomains count as them.
  func testWorkAppsFromTheBuzzList() {
    let groups: [String: FavoriteCatalog.Category] = [
      "Snapchat": .chat, "HEY": .mail, "1Password": .docs, "Bitwarden": .docs, "Grammarly": .docs, "OneDrive": .docs, "DeepL": .docs,
      "Typeform": .docs, "Zapier": .projects, "n8n": .projects, "Salesforce": .projects, "Zendesk": .projects, "Google Analytics": .projects,
    ]
    for (name, category) in groups { XCTAssertEqual(FavoriteCatalog.all.first { $0.name == name }?.category, category, name) }
    XCTAssertEqual(AppScopes.app(for: URL(string: "https://acme.lightning.force.com/lightning/r/Account/001/view"))?.name, "Salesforce")
    XCTAssertEqual(AppScopes.app(for: URL(string: "https://acme.zendesk.com/agent/tickets/12"))?.name, "Zendesk")
    XCTAssertEqual(AppScopes.app(for: URL(string: "https://acme.app.n8n.cloud/workflow/1"))?.name, "n8n")
    XCTAssertEqual(AppScopes.app(for: URL(string: "https://acme.1password.com/vaults"))?.name, "1Password")
    XCTAssertEqual(AppScopes.app(for: URL(string: "https://analytics.google.com/analytics/web/"))?.name, "Google Analytics")
  }

  func testChatsProjectsAndModelsAreRead() {
    XCTAssertEqual(place("deepseek", "https://chat.deepseek.com/a/chat/s/9f2e-11", "Pricing a launch - DeepSeek")?.url,
                   "https://chat.deepseek.com/a/chat/s/9f2e-11")
    XCTAssertEqual(place("deepseek", "https://chat.deepseek.com/a/chat/s/9f2e-11", "Pricing a launch - DeepSeek")?.name, "Pricing a launch")
    XCTAssertNil(place("deepseek", "https://chat.deepseek.com/a/chat/s/9f2e-11", "DeepSeek"), "a title naming only the app names nothing")
    XCTAssertEqual(place("kimi", "https://www.kimi.com/chat/d1ab", "Trip plan - Kimi")?.kind, "Chat")
    XCTAssertEqual(place("notebooklm", "https://notebook.google.com/notebook/7c1?authuser=0", "Dew research - NotebookLM")?.url,
                   "https://notebook.google.com/notebook/7c1")
    XCTAssertEqual(place("lmarena", "https://arena.ai/c/42", "Which model writes Swift - LMArena")?.name, "Which model writes Swift")
    XCTAssertEqual(place("manus", "https://manus.im/app/Ab12", "Find a venue - Manus")?.kind, "Task")
    XCTAssertEqual(place("genspark", "https://www.genspark.ai/agents?id=xyz&tab=1", "Market map - Genspark")?.url,
                   "https://www.genspark.ai/agents?id=xyz")
    XCTAssertEqual(place("hugging face", "https://huggingface.co/meta-llama/Llama-4-Scout?library=transformers", "meta-llama/Llama-4-Scout · Hugging Face")?.name,
                   "meta-llama/Llama-4-Scout")
    XCTAssertEqual(place("hugging face", "https://huggingface.co/datasets/openai/gsm8k/viewer", "openai/gsm8k · Datasets at Hugging Face")?.kind, "Dataset")
    XCTAssertEqual(place("hugging face", "https://huggingface.co/spaces/black-forest-labs/FLUX", "FLUX - a Hugging Face Space")?.url,
                   "https://huggingface.co/spaces/black-forest-labs/FLUX")
    XCTAssertNil(place("hugging face", "https://huggingface.co/docs/transformers", "Transformers"), "its docs aren't a model")
    XCTAssertEqual(place("openrouter", "https://openrouter.ai/example-lab/example-model-2", "Example Model 2 - API | OpenRouter")?.name,
                   "example-lab/example-model-2")
    XCTAssertNil(place("openrouter", "https://openrouter.ai/settings/keys", "Keys | OpenRouter"))
    XCTAssertEqual(place("google ai studio", "https://aistudio.google.com/prompts/1AbC", "Release notes draft | Google AI Studio")?.kind, "Prompt")
    XCTAssertNil(place("google ai studio", "https://aistudio.google.com/prompts/new_chat", "Untitled prompt | Google AI Studio"))
    XCTAssertEqual(place("bookface", "https://bookface.ycombinator.com/posts/123", "Demo Day RSVP | Bookface")?.kind, "Post")
    XCTAssertEqual(place("bookface", "https://bookface.ycombinator.com/company/123", "Sample Robotics | Bookface")?.kind, "Company")
    XCTAssertNil(place("duck.ai", "https://duck.ai/chat", "Duck.ai"), "its chats aren't in addresses")
  }

  /// Every new app of the six categories with their own readings has one; their searches take what's typed.
  func testTheirSearches() {
    XCTAssertEqual(AppScopes.scope(for: "bookface").search, "https://bookface.ycombinator.com/search?query=[searchTerms]")
    XCTAssertEqual(AppScopes.scope(for: "hugging face").search, "https://huggingface.co/models?search=[searchTerms]")
    XCTAssertEqual(AppScopes.scope(for: "openrouter").search, "https://openrouter.ai/models?q=[searchTerms]")
    for scope in AppScopes.newScopes {
      XCTAssertNotNil(AppScopes.app(id: scope.appID), "\(scope.appID) is a catalog app")
    }
  }
}
