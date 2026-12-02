import XCTest
@testable import DewCore

/// App scopes of the developer, AI, social, media, money and reading apps (`AppScopes.moreScopes`): what each one reads
/// from a page's address and title, one sample a line.
@MainActor
final class AppScopesMoreTests: XCTestCase {
  /// A visited page of an app, and the place it is (`kind` nil: not a place).
  private struct Sample {
    var app: String, url: String, title: String
    var kind: String?, name = "", detail: String?, place = ""
    var line: UInt
  }

  /// A page that is a place, at `at` (its own address when left out).
  private func place(_ app: String, _ url: String, _ title: String, _ kind: String, _ name: String, _ detail: String? = nil,
                     at: String? = nil, line: UInt = #line) -> Sample {
    Sample(app: app, url: url, title: title, kind: kind, name: name, detail: detail, place: at ?? url, line: line)
  }

  /// A page that isn't a place.
  private func none(_ app: String, _ url: String, _ title: String, line: UInt = #line) -> Sample {
    Sample(app: app, url: url, title: title, kind: nil, line: line)
  }

  private func entry(_ url: String, _ title: String, score: Double = 100) -> HistoryEntry {
    HistoryEntry(url: URL(string: url)!, lastVisitTitle: title, visitScore: score, lastVisit: Date())
  }

  private func check(_ samples: [Sample], file: StaticString = #filePath) {
    for sample in samples {
      let found = AppScopes.places(appID: sample.app, history: [entry(sample.url, sample.title)], tabs: [])
      let what = "\(sample.app): \(sample.url)"
      guard let kind = sample.kind else {
        XCTAssertTrue(found.isEmpty, "\(what) isn't a place, read as \(found.map { "\($0.kind) \($0.name)" })", file: file, line: sample.line)
        continue
      }
      guard let place = found.first else {
        XCTFail("\(what) is a \(kind), read as nothing", file: file, line: sample.line)
        continue
      }
      XCTAssertEqual(place.kind, kind, what, file: file, line: sample.line)
      XCTAssertEqual(place.name, sample.name, what, file: file, line: sample.line)
      XCTAssertEqual(place.detail, sample.detail, what, file: file, line: sample.line)
      XCTAssertEqual(place.url.absoluteString, sample.place, what, file: file, line: sample.line)
      XCTAssertTrue(AppScopes.scope(for: sample.app).kinds.contains(kind), "\(what): \(kind) is one of the app's kinds", file: file, line: sample.line)
    }
  }

  func testDeveloperApps() {
    check([
      place("gitlab", "https://gitlab.com/gitlab-org/gitlab", "GitLab.org / GitLab · GitLab", "Project", "gitlab-org/gitlab"),
      place("gitlab", "https://gitlab.com/gitlab-org/gitlab/-/tree/master/app", "app · master · GitLab.org / GitLab · GitLab",
            "Project", "gitlab-org/gitlab", at: "https://gitlab.com/gitlab-org/gitlab"),
      place("gitlab", "https://gitlab.com/gitlab-org/gitlab/-/merge_requests/1/diffs",
            "Enhance the LDAP group synchronization (!1) · Merge requests · GitLab.org / GitLab · GitLab",
            "Merge request", "Enhance the LDAP group synchronization", "gitlab-org/gitlab !1",
            at: "https://gitlab.com/gitlab-org/gitlab/-/merge_requests/1"),
      place("gitlab", "https://gitlab.com/northwind/web/dew/-/issues/7",
            "The bar - it flickers (#7) · Issues · Northwind Labs / Web / Dew · GitLab",
            "Issue", "The bar - it flickers", "northwind/web/dew #7"),
      none("gitlab", "https://gitlab.com/dashboard/merge_requests", "Merge requests · GitLab"),
      none("gitlab", "https://gitlab.com/gitlab-org", "GitLab.org · GitLab"),
      none("gitlab", "https://about.gitlab.com/blog/a-post/", "A post | GitLab"),

      place("vercel", "https://vercel.com/northwind/dew-web/deployments", "Deployments – Vercel", "Project", "dew-web",
            "northwind", at: "https://vercel.com/northwind/dew-web"),
      none("vercel", "https://vercel.com/northwind/~/settings", "Settings – Vercel"),
      none("vercel", "https://vercel.com/docs/functions", "Vercel Functions"),
      none("vercel", "https://vercel.com/northwind", "Overview – Vercel"),

      place("netlify", "https://app.netlify.com/sites/dew-docs/deploys", "Deploys | dew-docs | Netlify", "Project", "dew-docs",
            at: "https://app.netlify.com/sites/dew-docs"),
      place("netlify", "https://app.netlify.com/projects/dew-docs/overview", "Netlify", "Project", "dew-docs",
            at: "https://app.netlify.com/projects/dew-docs"),
      place("netlify", "https://app.netlify.com/teams/northwind/sites", "Netlify", "Team", "northwind",
            at: "https://app.netlify.com/teams/northwind"),
      none("netlify", "https://app.netlify.com/user/settings", "Netlify"),

      place("cloudflare", "https://dash.cloudflare.com/0123456789abcdef0123456789abcdef/northwind.test/dns/records",
            "Cloudflare", "Domain", "northwind.test",
            at: "https://dash.cloudflare.com/0123456789abcdef0123456789abcdef/northwind.test"),
      place("cloudflare", "https://dash.cloudflare.com/0123456789abcdef0123456789abcdef/workers/services/view/dew-api/production/metrics",
            "Cloudflare", "Worker", "dew-api",
            at: "https://dash.cloudflare.com/0123456789abcdef0123456789abcdef/workers/services/view/dew-api/production"),
      place("cloudflare", "https://dash.cloudflare.com/0123456789abcdef0123456789abcdef/pages/view/dew-site/settings", "Cloudflare",
            "Pages project", "dew-site", at: "https://dash.cloudflare.com/0123456789abcdef0123456789abcdef/pages/view/dew-site"),
      place("cloudflare", "https://dash.cloudflare.com/0123456789abcdef0123456789abcdef/r2/default/buckets/dew-updates/settings", "Cloudflare",
            "Bucket", "dew-updates", at: "https://dash.cloudflare.com/0123456789abcdef0123456789abcdef/r2/default/buckets/dew-updates"),
      none("cloudflare", "https://dash.cloudflare.com/0123456789abcdef0123456789abcdef/workers-and-pages", "Cloudflare"),
      none("cloudflare", "https://dash.cloudflare.com/profile/api-tokens", "Cloudflare"),

      place("supabase", "https://supabase.com/dashboard/project/abcdefghijklmnopqrst/editor/17203",
            "users | Table Editor | dew-prod | Northwind Labs | Supabase",
            "Project", "dew-prod", "Northwind Labs", at: "https://supabase.com/dashboard/project/abcdefghijklmnopqrst"),
      place("supabase", "https://supabase.com/dashboard/project/abcdefghijklmnopqrst",
            "dew-prod | Northwind Labs | Supabase", "Project", "dew-prod", "Northwind Labs"),
      none("supabase", "https://supabase.com/dashboard/org/northwind/billing", "Billing | Northwind Labs | Supabase"),
      none("supabase", "https://supabase.com/docs/guides/auth", "Auth | Supabase Docs"),

      place("sentry", "https://northwind.sentry.io/issues/5123456789/?project=42",
            "TypeError: Cannot read properties of undefined — northwind — Sentry",
            "Issue", "TypeError: Cannot read properties of undefined", "northwind",
            at: "https://northwind.sentry.io/issues/5123456789"),
      place("sentry", "https://sentry.io/organizations/northwind/issues/5123456789/events/",
            "NSInvalidArgumentException: -[Bar open] — northwind — Sentry",
            "Issue", "NSInvalidArgumentException: -[Bar open]", "northwind",
            at: "https://sentry.io/organizations/northwind/issues/5123456789"),
      place("sentry", "https://northwind.sentry.io/projects/dew-mac/?project=42",
            "Project dew-mac — northwind — Sentry", "Project", "dew-mac", "northwind",
            at: "https://northwind.sentry.io/projects/dew-mac"),
      place("sentry", "https://northwind.sentry.io/dashboard/7/", "Crash-free sessions — northwind — Sentry",
            "Dashboard", "Crash-free sessions", "northwind", at: "https://northwind.sentry.io/dashboard/7"),
      none("sentry", "https://northwind.sentry.io/issues/", "Issues — northwind — Sentry"),
      none("sentry", "https://sentry.io/pricing/", "Plans and Pricing | Sentry"),

      place("postman", "https://web.postman.co/workspace/Dew-API~0f0f0f0f-1111-2222-3333-444444444444/collection/123-abc", "Postman",
            "Workspace", "Dew API", at: "https://web.postman.co/workspace/Dew-API~0f0f0f0f-1111-2222-3333-444444444444"),
      none("postman", "https://web.postman.co/home", "Postman"),

      place("replit", "https://replit.com/@northwind/Dew-Landing?v=1", "Dew Landing - Replit", "App", "Dew Landing",
            "@northwind", at: "https://replit.com/@northwind/Dew-Landing"),
      place("replit", "https://replit.com/@northwind/price-bot", "Replit", "App", "Price bot", "@northwind"),
      none("replit", "https://replit.com/@northwind", "northwind - Replit"),
      none("replit", "https://replit.com/pricing", "Pricing - Replit"),

      place("stack overflow", "https://stackoverflow.com/questions/11227809/why-is-processing-a-sorted-array-faster-than-processing-an-unsorted-array",
            "java - Why is processing a sorted array faster than processing an unsorted array? - Stack Overflow",
            "Question", "Why is processing a sorted array faster than processing an unsorted array?", "java"),
      place("stack overflow", "https://stackoverflow.com/questions/24002369/how-do-i-call-objective-c-code-from-swift/24005242",
            "How do I call Objective-C code from Swift? - Stack Overflow", "Question", "How do I call Objective-C code from Swift?",
            at: "https://stackoverflow.com/questions/24002369/how-do-i-call-objective-c-code-from-swift"),
      place("stack overflow", "https://stackoverflow.com/questions/tagged/swift?tab=Newest", "Newest 'swift' Questions - Stack Overflow",
            "Tag", "swift", at: "https://stackoverflow.com/questions/tagged/swift"),
      none("stack overflow", "https://stackoverflow.com/users/22656/jon-skeet", "User Jon Skeet - Stack Overflow"),

      place("aws console", "https://us-east-1.console.aws.amazon.com/ec2/home?region=us-east-1#Instances:", "Instances | EC2 | us-east-1",
            "Service", "EC2", "us-east-1", at: "https://us-east-1.console.aws.amazon.com/ec2/home?region=us-east-1"),
      place("aws console", "https://eu-west-1.console.aws.amazon.com/ecs/v2/clusters/dew/services?region=eu-west-1", "Clusters | Elastic Container Service",
            "Service", "ECS", "eu-west-1", at: "https://eu-west-1.console.aws.amazon.com/ecs/home?region=eu-west-1"),
      place("aws console", "https://us-east-1.console.aws.amazon.com/s3/buckets/dew-updates?region=us-east-1&bucketType=general&tab=objects",
            "dew-updates - S3 bucket | S3 | us-east-1", "Bucket", "dew-updates", "us-east-1",
            at: "https://us-east-1.console.aws.amazon.com/s3/buckets/dew-updates?region=us-east-1"),
      place("aws console", "https://us-east-1.console.aws.amazon.com/lambda/home?region=us-east-1#/functions/dew-notes?tab=code",
            "dew-notes | Functions | Lambda", "Function", "dew-notes", "us-east-1",
            at: "https://us-east-1.console.aws.amazon.com/lambda/home?region=us-east-1#/functions/dew-notes"),
      place("aws console", "https://console.aws.amazon.com/iam/home#/users", "Users | IAM | Global", "Service", "IAM",
            at: "https://console.aws.amazon.com/iam/home"),
      none("aws console", "https://us-east-1.console.aws.amazon.com/console/home?region=us-east-1", "Console Home | Console Home | us-east-1"),
    ])
  }

  func testAIApps() {
    check([
      place("chatgpt", "https://chatgpt.com/c/6730a1b2-3c4d-8001-9e8f-0123456789ab", "Swift URL parsing", "Chat", "Swift URL parsing"),
      place("chatgpt", "https://chatgpt.com/g/g-p-67a1b2c3d4e5f6a7b8c9d0e1f2a3b4c5-dew-launch/c/6730a1b2-3c4d-8001-9e8f-0123456789ab",
            "Launch post draft", "Chat", "Launch post draft", "Dew launch"),
      place("chatgpt", "https://chatgpt.com/g/g-p-67a1b2c3d4e5f6a7b8c9d0e1f2a3b4c5-dew-launch/project", "ChatGPT - Dew launch", "Project", "Dew launch"),
      place("chatgpt", "https://chatgpt.com/g/g-2DQzU5UZl-code-copilot", "ChatGPT - Code Copilot", "GPT", "Code Copilot"),
      none("chatgpt", "https://chatgpt.com/c/6730a1b2-3c4d-8001-9e8f-0123456789ab", "ChatGPT"),
      none("chatgpt", "https://chatgpt.com/gpts", "ChatGPT - GPTs"),

      place("claude", "https://claude.ai/chat/0a1b2c3d-4e5f-6789-abcd-ef0123456789", "App scopes for web apps - Claude", "Chat", "App scopes for web apps"),
      place("claude", "https://claude.ai/project/0a1b2c3d-4e5f-6789-abcd-ef0123456789", "Dew - Claude", "Project", "Dew"),
      none("claude", "https://claude.ai/chat/0a1b2c3d-4e5f-6789-abcd-ef0123456789", "Claude"),
      none("claude", "https://claude.ai/settings/profile", "Settings - Claude"),

      place("gemini", "https://gemini.google.com/app/0123456789abcdef", "\u{200E}Gemini - Trip to Lisbon", "Chat", "Trip to Lisbon"),
      place("gemini", "https://gemini.google.com/u/1/gem/0123456789ab", "Writing editor - Gemini", "Gem", "Writing editor"),
      none("gemini", "https://gemini.google.com/app/0123456789abcdef", "\u{200E}Google Gemini"),
      none("gemini", "https://gemini.google.com/app", "\u{200E}Gemini - direct access to Google AI"),

      place("perplexity", "https://www.perplexity.ai/spaces/dew-research-AbC123xyz", "Dew research", "Space", "Dew research"),
      place("perplexity", "https://www.perplexity.ai/page/how-browsers-render-AbC123xyz", "Perplexity", "Page", "How browsers render"),
      none("perplexity", "https://www.perplexity.ai/library", "Perplexity"),

      place("grok", "https://grok.com/c/0a1b2c3d-4e5f-6789-abcd-ef0123456789?rid=1", "Rust lifetimes - Grok", "Chat", "Rust lifetimes",
            at: "https://grok.com/c/0a1b2c3d-4e5f-6789-abcd-ef0123456789"),
      place("grok", "https://grok.com/project/0a1b2c3d-4e5f-6789-abcd-ef0123456789", "Dew - Grok", "Project", "Dew"),
      none("grok", "https://grok.com/c/0a1b2c3d-4e5f-6789-abcd-ef0123456789", "Grok"),

      place("microsoft copilot", "https://copilot.microsoft.com/chats/AbCdEf123456", "Packing list | Microsoft Copilot", "Chat", "Packing list"),
      none("microsoft copilot", "https://copilot.microsoft.com/chats/AbCdEf123456", "Microsoft Copilot: Your AI companion"),

      place("le chat", "https://chat.mistral.ai/chat/0a1b2c3d-4e5f-6789-abcd-ef0123456789", "Croissant recipe - Le Chat", "Chat", "Croissant recipe"),
      none("le chat", "https://chat.mistral.ai/chat/0a1b2c3d-4e5f-6789-abcd-ef0123456789", "Le Chat - Mistral AI"),
      none("le chat", "https://chat.mistral.ai/chat", "Le Chat - Mistral AI"),

      place("v0", "https://v0.app/chat/dew-landing-page-b3XyZ12abCd", "Dew landing page - v0 by Vercel", "Chat", "Dew landing page"),
      place("v0", "https://v0.dev/chat/pricing-table-b3XyZ12abCd", "v0", "Chat", "Pricing table", at: "https://v0.app/chat/pricing-table-b3XyZ12abCd"),
      place("v0", "https://v0.app/chat/projects/AbCdEf123456", "Dew site - v0 by Vercel", "Project", "Dew site"),
      none("v0", "https://v0.app/chat", "v0 by Vercel"),

      place("lovable", "https://lovable.dev/projects/0a1b2c3d-4e5f-6789-abcd-ef0123456789", "dew-waitlist - Lovable", "Project", "dew-waitlist"),
      none("lovable", "https://lovable.dev/projects/0a1b2c3d-4e5f-6789-abcd-ef0123456789", "Lovable"),
      none("lovable", "https://lovable.dev/pricing", "Pricing - Lovable"),
    ])
  }

  /// Perplexity's threads live under "/search/", which `places` leaves out as a search's results (see
  /// `LazySearchScoring.isSearchResultsPage`): its own reading is checked here.
  func testPerplexityReadsAThread() {
    let scope = AppScopes.scope(for: "perplexity")
    let thread = scope.place(URL(string: "https://www.perplexity.ai/search/how-do-browsers-pick-a-font-AbC123xyz?s=u")!, "how do browsers pick a font")
    XCTAssertEqual(thread?.kind, "Thread")
    XCTAssertEqual(thread?.name, "how do browsers pick a font")
    XCTAssertEqual(thread?.url.absoluteString, "https://www.perplexity.ai/search/how-do-browsers-pick-a-font-AbC123xyz")
    XCTAssertNil(scope.place(URL(string: "https://www.perplexity.ai/search/new?q=fonts")!, "Perplexity"))
  }

  func testSocialApps() {
    check([
      place("x", "https://x.com/NASA", "(3) NASA (@NASA) / X", "Profile", "NASA", "@NASA"),
      place("x", "https://twitter.com/NASA/media", "NASA (@NASA) / Twitter", "Profile", "NASA", "@NASA", at: "https://x.com/NASA"),
      place("x", "https://x.com/northwind_hq", "X", "Profile", "@northwind_hq"),
      place("x", "https://x.com/NASA/status/1857000000000000000/photo/1", "NASA on X: \"Liftoff! The crew is on the way to the station.\" / X",
            "Post", "Liftoff! The crew is on the way to the station.", "@NASA", at: "https://x.com/NASA/status/1857000000000000000"),
      place("x", "https://x.com/i/lists/1234567890", "@NASA/Astronauts / X", "List", "Astronauts", "@NASA"),
      place("x", "https://x.com/i/communities/1493446837214187523", "Build in Public / X", "Community", "Build in Public"),
      none("x", "https://x.com/home", "(3) Home / X"),
      none("x", "https://x.com/i/bookmarks", "Bookmarks / X"),
      none("x", "https://x.com/settings/account", "Settings / X"),

      place("instagram", "https://www.instagram.com/nasa/", "NASA (@nasa) • Instagram photos and videos", "Profile", "NASA", "@nasa",
            at: "https://www.instagram.com/nasa"),
      place("instagram", "https://www.instagram.com/northwind.hq/reels/", "Instagram", "Profile", "@northwind.hq",
            at: "https://www.instagram.com/northwind.hq"),
      place("instagram", "https://www.instagram.com/p/DCabc123XYZ/?img_index=1", "NASA on Instagram: \"A new view of the Pillars of Creation.\"",
            "Post", "A new view of the Pillars of Creation.", "NASA", at: "https://www.instagram.com/p/DCabc123XYZ"),
      none("instagram", "https://www.instagram.com/direct/inbox/", "Inbox • Direct"),
      none("instagram", "https://www.instagram.com/explore/", "Instagram"),
      none("instagram", "https://www.instagram.com/reel/DCabc123XYZ/", "Instagram"),

      place("threads", "https://www.threads.com/@zuck", "Mark Zuckerberg (@zuck) • Threads, Say more", "Profile", "Mark Zuckerberg", "@zuck"),
      place("threads", "https://www.threads.net/@northwind/replies", "Threads", "Profile", "@northwind",
            at: "https://www.threads.com/@northwind"),
      none("threads", "https://www.threads.com/@zuck/post/DCabc123", "Threads"),
      none("threads", "https://www.threads.com/activity", "Activity • Threads"),

      place("linkedin", "https://www.linkedin.com/in/jane-doe-1a2b3c/", "(2) Jane Doe | LinkedIn", "Profile", "Jane Doe",
            at: "https://www.linkedin.com/in/jane-doe-1a2b3c"),
      place("linkedin", "https://www.linkedin.com/in/williamhgates/", "Bill Gates - Chair, Gates Foundation and Founder, Breakthrough Energy | LinkedIn",
            "Profile", "Bill Gates", at: "https://www.linkedin.com/in/williamhgates"),
      place("linkedin", "https://www.linkedin.com/company/northwind/posts/?feedView=all",
            "Northwind Labs: Posts | LinkedIn", "Company", "Northwind Labs",
            at: "https://www.linkedin.com/company/northwind"),
      place("linkedin", "https://www.linkedin.com/jobs/view/4012345678/?refId=abc",
            "Senior macOS Engineer | Northwind Labs | LinkedIn", "Job", "Senior macOS Engineer", "Northwind Labs",
            at: "https://www.linkedin.com/jobs/view/4012345678"),
      none("linkedin", "https://www.linkedin.com/feed/", "(2) Feed | LinkedIn"),
      none("linkedin", "https://www.linkedin.com/in/jane-doe-1a2b3c/recent-activity/all/", "Activity | Jane Doe | LinkedIn"),
      none("linkedin", "https://www.linkedin.com/messaging/thread/2-abc/", "Messaging | LinkedIn"),

      place("reddit", "https://www.reddit.com/r/swift/", "r/swift", "Subreddit", "r/swift", at: "https://www.reddit.com/r/swift"),
      place("reddit", "https://www.reddit.com/r/swift/top/?t=week", "r/swift", "Subreddit", "r/swift", at: "https://www.reddit.com/r/swift"),
      place("reddit", "https://www.reddit.com/r/swift/comments/1abcde/what_is_new_in_swift_6/kxyz123/", "What is new in Swift 6 : r/swift",
            "Post", "What is new in Swift 6", "r/swift", at: "https://www.reddit.com/r/swift/comments/1abcde/what_is_new_in_swift_6"),
      place("reddit", "https://old.reddit.com/r/swift/comments/1abcde/what_is_new_in_swift_6/", "What is new in Swift 6 : swift",
            "Post", "What is new in Swift 6", "r/swift", at: "https://old.reddit.com/r/swift/comments/1abcde/what_is_new_in_swift_6"),
      place("reddit", "https://www.reddit.com/user/spez/", "spez (u/spez) - Reddit", "User", "u/spez", at: "https://www.reddit.com/user/spez"),
      none("reddit", "https://www.reddit.com/r/popular/", "r/popular"),
      none("reddit", "https://www.reddit.com/settings/account", "Reddit - Settings"),

      place("facebook", "https://www.facebook.com/groups/swiftlang/", "(2) Swift Developers | Facebook", "Group", "Swift Developers",
            at: "https://www.facebook.com/groups/swiftlang"),
      place("facebook", "https://www.facebook.com/zuck", "Mark Zuckerberg | Facebook", "Profile", "Mark Zuckerberg"),
      place("facebook", "https://www.facebook.com/profile.php?id=100012345678901&sk=about", "Jane Doe | Facebook", "Profile", "Jane Doe",
            at: "https://www.facebook.com/profile.php?id=100012345678901"),
      place("facebook", "https://www.facebook.com/events/1234567890123456/", "Dew launch party | Facebook", "Event", "Dew launch party",
            at: "https://www.facebook.com/events/1234567890123456"),
      none("facebook", "https://www.facebook.com/zuck", "Facebook"),
      none("facebook", "https://www.facebook.com/marketplace/", "Marketplace | Facebook"),
      none("facebook", "https://www.facebook.com/groups/feed/", "Groups | Facebook"),

      place("bluesky", "https://bsky.app/profile/bsky.app", "(1) Bluesky (@bsky.app) — Bluesky", "Profile", "Bluesky", "@bsky.app"),
      place("bluesky", "https://bsky.app/profile/northwind.bsky.social", "@northwind.bsky.social on Bluesky", "Profile",
            "@northwind.bsky.social"),
      place("bluesky", "https://bsky.app/profile/bsky.app/feed/whats-hot", "Discover — Bluesky", "Feed", "Discover", "@bsky.app"),
      place("bluesky", "https://bsky.app/profile/northwind.bsky.social/lists/3kabc123", "Browser people — Bluesky",
            "List", "Browser people", "@northwind.bsky.social"),
      none("bluesky", "https://bsky.app/profile/bsky.app/post/3l6oveex3ii2l", "@bsky.app on Bluesky"),
      none("bluesky", "https://bsky.app/notifications", "Notifications — Bluesky"),

      place("pinterest", "https://www.pinterest.com/janed/home-office-ideas/", "Home office ideas", "Board", "Home office ideas", "janed",
            at: "https://www.pinterest.com/janed/home-office-ideas"),
      place("pinterest", "https://www.pinterest.com/pinterest/", "Pinterest (pinterest) - Profile | Pinterest", "Profile", "Pinterest",
            at: "https://www.pinterest.com/pinterest"),
      place("pinterest", "https://www.pinterest.com/janed/_saved/", "Pinterest", "Profile", "janed", at: "https://www.pinterest.com/janed"),
      none("pinterest", "https://www.pinterest.com/pin/1234567890/", "Pin on Home office ideas"),
      none("pinterest", "https://www.pinterest.com/ideas/", "Pinterest"),

      place("tiktok", "https://www.tiktok.com/@nasa", "NASA (@nasa) | TikTok", "Profile", "NASA", "@nasa"),
      place("tiktok", "https://www.tiktok.com/@northwind?lang=en", "TikTok - Make Your Day", "Profile", "@northwind",
            at: "https://www.tiktok.com/@northwind"),
      none("tiktok", "https://www.tiktok.com/@nasa/video/7301234567890123456", "TikTok - Make Your Day"),
      none("tiktok", "https://www.tiktok.com/foryou", "TikTok - Make Your Day"),

      place("hacker news", "https://news.ycombinator.com/item?id=8863", "My YC app: Dropbox - Throw away your USB drive | Hacker News",
            "Post", "My YC app: Dropbox - Throw away your USB drive"),
      place("hacker news", "https://news.ycombinator.com/user?id=pg", "Profile: pg | Hacker News", "User", "pg"),
      none("hacker news", "https://news.ycombinator.com/newest", "New Links | Hacker News"),
      none("hacker news", "https://news.ycombinator.com/", "Hacker News"),

      place("product hunt", "https://www.producthunt.com/products/dew-browser/reviews", "Dew: The browser that tidies itself | Product Hunt",
            "Product", "Dew", at: "https://www.producthunt.com/products/dew-browser"),
      place("product hunt", "https://www.producthunt.com/posts/dew-browser", "Product Hunt", "Product", "Dew browser"),
      place("product hunt", "https://www.producthunt.com/@rrhoover", "Ryan Hoover's profile on Product Hunt | Product Hunt", "Profile",
            "Ryan Hoover", "@rrhoover"),
      none("product hunt", "https://www.producthunt.com/leaderboard/daily/2026/11/11", "Best of November 11, 2026 | Product Hunt"),
    ])
  }

  func testMediaApps() {
    check([
      place("youtube", "https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=PLabc&index=2&t=42s",
            "(3) Rick Astley - Never Gonna Give You Up (Official Video) (4K Remaster) - YouTube",
            "Video", "Rick Astley - Never Gonna Give You Up (Official Video) (4K Remaster)", at: "https://www.youtube.com/watch?v=dQw4w9WgXcQ"),
      place("youtube", "https://m.youtube.com/shorts/AbCdEfGhIjK", "A short - YouTube", "Video", "A short", at: "https://www.youtube.com/shorts/AbCdEfGhIjK"),
      place("youtube", "https://www.youtube.com/@mkbhd/videos", "Marques Brownlee - YouTube", "Channel", "Marques Brownlee",
            at: "https://www.youtube.com/@mkbhd"),
      place("youtube", "https://www.youtube.com/channel/UCBJycsmduvYEL83R_U4JriQ", "Marques Brownlee - YouTube", "Channel", "Marques Brownlee"),
      place("youtube", "https://www.youtube.com/playlist?list=PLBsP89CPrMeM2MmF4suOeT0vsic9nEC2Y", "First Impressions! - YouTube",
            "Playlist", "First Impressions!"),
      none("youtube", "https://www.youtube.com/feed/subscriptions", "Subscriptions - YouTube"),
      none("youtube", "https://www.youtube.com/results?search_query=swift", "swift - YouTube"),
      none("youtube", "https://www.youtube.com/", "YouTube"),

      place("spotify", "https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M?si=abc", "Today's Top Hits | Spotify Playlist",
            "Playlist", "Today's Top Hits", at: "https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M"),
      place("spotify", "https://open.spotify.com/playlist/5abcDEF", "Dew launch - playlist by Northwind Labs | Spotify",
            "Playlist", "Dew launch", "Northwind Labs"),
      place("spotify", "https://open.spotify.com/intl-de/artist/4tZwfgrHOc3mvqYlEYSvVi", "Daft Punk | Spotify", "Artist", "Daft Punk",
            at: "https://open.spotify.com/artist/4tZwfgrHOc3mvqYlEYSvVi"),
      place("spotify", "https://open.spotify.com/album/4m2880jivSbbyEGAKfITCa", "Random Access Memories - Album by Daft Punk | Spotify",
            "Album", "Random Access Memories", "Daft Punk"),
      place("spotify", "https://open.spotify.com/show/2MAi0BvDc6GTFvKFPXnkCL", "Lex Fridman Podcast | Podcast on Spotify", "Podcast", "Lex Fridman Podcast"),
      place("spotify", "https://open.spotify.com/collection/tracks", "Spotify – Liked Songs", "Playlist", "Liked Songs"),
      none("spotify", "https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M", "Get Lucky (feat. Pharrell Williams) • Daft Punk"),
      none("spotify", "https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M", "Spotify – Web Player"),
      none("spotify", "https://open.spotify.com/search/daft%20punk", "Spotify – Search"),

      place("apple music", "https://music.apple.com/us/album/1989-taylors-version/1708308989?i=1708308996",
            "\u{200E}1989 (Taylor's Version) - Album by Taylor Swift - Apple Music", "Album", "1989 (Taylor's Version)", "Taylor Swift",
            at: "https://music.apple.com/us/album/1989-taylors-version/1708308989"),
      place("apple music", "https://music.apple.com/us/playlist/todays-hits/pl.f4d106fed2bd41149aaacabb233eb5eb",
            "\u{200E}Today’s Hits - Playlist - Apple Music", "Playlist", "Today’s Hits"),
      place("apple music", "https://music.apple.com/us/artist/taylor-swift/159260351", "\u{200E}Taylor Swift - Apple Music", "Artist", "Taylor Swift"),
      place("apple music", "https://music.apple.com/gb/album/random-access-memories/617154241", "Apple Music", "Album", "Random access memories"),
      none("apple music", "https://music.apple.com/us/browse", "\u{200E}Browse - Apple Music"),
      none("apple music", "https://music.apple.com/library/recently-added", "Apple Music"),

      place("youtube music", "https://music.youtube.com/playlist?list=RDCLAK5uy_kmPRjHDECIcuVwnKsx2Ng7fyNgFKWNJFs&playnext=1", "The Hit List - YouTube Music",
            "Playlist", "The Hit List", at: "https://music.youtube.com/playlist?list=RDCLAK5uy_kmPRjHDECIcuVwnKsx2Ng7fyNgFKWNJFs"),
      place("youtube music", "https://music.youtube.com/browse/MPREb_abc123DEF", "Random Access Memories - YouTube Music", "Album", "Random Access Memories"),
      place("youtube music", "https://music.youtube.com/channel/UCabc123DEF", "Daft Punk - YouTube Music", "Artist", "Daft Punk"),
      place("youtube music", "https://music.youtube.com/watch?v=5NV6Rdv1a3I&list=RDAMVM5NV6Rdv1a3I", "Get Lucky - YouTube Music", "Song", "Get Lucky",
            at: "https://music.youtube.com/watch?v=5NV6Rdv1a3I"),
      none("youtube music", "https://music.youtube.com/library", "YouTube Music"),
      none("youtube music", "https://music.youtube.com/playlist?list=LM", "YouTube Music"),

      place("netflix", "https://www.netflix.com/title/80057281", "Watch Stranger Things | Netflix Official Site", "Title", "Stranger Things"),
      place("netflix", "https://www.netflix.com/de-en/title/80057281?trackId=1", "Stranger Things | Netflix", "Title", "Stranger Things",
            at: "https://www.netflix.com/title/80057281"),
      none("netflix", "https://www.netflix.com/browse", "Home - Netflix"),
      none("netflix", "https://www.netflix.com/watch/80057281", "Netflix"),

      place("soundcloud", "https://soundcloud.com/flume", "Stream Flume music | Listen to songs, albums, playlists for free on SoundCloud", "Artist", "Flume"),
      place("soundcloud", "https://soundcloud.com/flume/never-be-like-you-feat-kai?in=flume/sets/skin",
            "Stream Never Be Like You feat. Kai by Flume | Listen online for free on SoundCloud", "Track", "Never Be Like You feat. Kai", "Flume",
            at: "https://soundcloud.com/flume/never-be-like-you-feat-kai"),
      place("soundcloud", "https://soundcloud.com/flume/sets/skin", "Stream Flume | Listen to SKIN playlist online for free on SoundCloud",
            "Playlist", "SKIN", "Flume"),
      place("soundcloud", "https://soundcloud.com/northwind-audio/dew-chime", "SoundCloud", "Track", "Dew chime",
            "Northwind audio"),
      none("soundcloud", "https://soundcloud.com/discover", "Discover the top streamed music and songs online on SoundCloud"),
      none("soundcloud", "https://soundcloud.com/you/likes", "Hear the tracks you’ve liked on SoundCloud"),

      place("twitch", "https://www.twitch.tv/shroud", "Shroud - Twitch", "Channel", "Shroud"),
      place("twitch", "https://www.twitch.tv/Shroud/videos?filter=clips", "Twitch", "Channel", "Shroud", at: "https://www.twitch.tv/shroud"),
      place("twitch", "https://www.twitch.tv/directory/category/just-chatting", "Just Chatting - Twitch", "Category", "Just Chatting"),
      none("twitch", "https://www.twitch.tv/directory/following", "Following - Twitch"),
      none("twitch", "https://www.twitch.tv/videos/2301234567", "A stream - shroud on Twitch"),

      place("prime video", "https://www.primevideo.com/detail/0KRGHGZCHKS920ZQGY5LBRF7MA/ref=atv_hm_hom_c_1", "Prime Video: The Boys - Season 1",
            "Title", "The Boys - Season 1", at: "https://www.primevideo.com/detail/0KRGHGZCHKS920ZQGY5LBRF7MA"),
      none("prime video", "https://www.primevideo.com/storefront/home", "Prime Video"),

      place("disney+", "https://www.disneyplus.com/browse/entity-b39aa962-be56-4b09-a536-98617031717f",
            "Marvel Studios' Avengers: Endgame | Watch on Disney+", "Title", "Marvel Studios' Avengers: Endgame"),
      place("disney+", "https://www.disneyplus.com/series/the-mandalorian/3jLIGMDYINqD", "The Mandalorian | Watch Full Episodes | Disney+",
            "Title", "The Mandalorian"),
      none("disney+", "https://www.disneyplus.com/browse/entity-b39aa962-be56-4b09-a536-98617031717f", "Disney+"),
      none("disney+", "https://www.disneyplus.com/home", "Disney+ | Stream new Originals, blockbusters and series"),

      place("loom", "https://www.loom.com/share/3d0b326f650749bbb1fa13895dcd6563?sid=abc", "Video to markdown! | Loom", "Video", "Video to markdown!",
            at: "https://www.loom.com/share/3d0b326f650749bbb1fa13895dcd6563"),
      place("loom", "https://www.loom.com/share/folder/0123456789abcdef0123456789abcdef", "Dew demos | Loom", "Folder", "Dew demos"),
      none("loom", "https://www.loom.com/looms/videos", "Library | Loom"),
    ])
  }

  func testMoneyApps() {
    check([
      place("stripe", "https://dashboard.stripe.com/payments?status[0]=successful",
            "Payments – Northwind Labs – Stripe", "Section", "Payments", at: "https://dashboard.stripe.com/payments"),
      place("stripe", "https://dashboard.stripe.com/test/customers/cus_Abc123", "Stripe", "Section", "Customers", "Test mode",
            at: "https://dashboard.stripe.com/test/customers"),
      place("stripe", "https://dashboard.stripe.com/acct_1AbcDEF/balance/overview", "Stripe", "Section", "Balances",
            at: "https://dashboard.stripe.com/acct_1AbcDEF/balance"),
      none("stripe", "https://dashboard.stripe.com/settings/user", "Stripe"),
      none("stripe", "https://dashboard.stripe.com/login", "Sign in to your Stripe account"),

      place("mercury", "https://app.mercury.com/transactions?status=pending", "Mercury", "Section", "Transactions", at: "https://app.mercury.com/transactions"),
      place("mercury", "https://app.mercury.com/accounts/0a1b2c3d-4e5f-6789-abcd-ef0123456789", "Mercury", "Section", "Accounts",
            at: "https://app.mercury.com/accounts"),
      none("mercury", "https://app.mercury.com/dashboard", "Mercury"),
      none("mercury", "https://app.mercury.com/settings/team", "Mercury"),

      place("ramp", "https://app.ramp.com/bill-pay/bills", "Ramp", "Section", "Bill pay", at: "https://app.ramp.com/bill-pay"),
      none("ramp", "https://app.ramp.com/home", "Ramp"),

      place("paypal", "https://www.paypal.com/myaccount/activities/?free_text_search=dew", "PayPal: Activity", "Page", "Activity",
            at: "https://www.paypal.com/myaccount/activities"),
      place("paypal", "https://www.paypal.com/myaccount/money/", "PayPal: Wallet", "Page", "Wallet", at: "https://www.paypal.com/myaccount/money"),
      none("paypal", "https://www.paypal.com/myaccount/summary", "PayPal: Summary"),
      none("paypal", "https://www.paypal.com/us/home", "Pay, Send and Save Money with PayPal | PayPal US"),

      place("shopify", "https://admin.shopify.com/store/dew-merch", "Dew Merch · Home · Shopify", "Store", "dew-merch"),
      place("shopify", "https://admin.shopify.com/store/dew-merch/orders?status=open", "Dew Merch · Orders · Shopify", "Section", "Orders", "dew-merch",
            at: "https://admin.shopify.com/store/dew-merch/orders"),
      place("shopify", "https://admin.shopify.com/store/dew-merch/products/8123456789012", "Dew Merch · Dew mug · Shopify", "Product", "Dew mug", "dew-merch"),
      place("shopify", "https://admin.shopify.com/store/dew-merch/orders/5123456789012", "Dew Merch · Orders · #1001 · Shopify", "Order", "#1001", "dew-merch"),
      none("shopify", "https://admin.shopify.com/store/dew-merch/settings/payments", "Dew Merch · Payments · Shopify"),
      none("shopify", "https://admin.shopify.com/store/dew-merch/products/8123456789012", "Dew Merch · Products · Shopify"),

      place("quickbooks", "https://qbo.intuit.com/app/invoices", "QuickBooks", "Section", "Invoices"),
      place("quickbooks", "https://app.qbo.intuit.com/app/reportlist?tab=standard", "QuickBooks", "Section", "Reports",
            at: "https://app.qbo.intuit.com/app/reportlist"),
      none("quickbooks", "https://qbo.intuit.com/app/homepage", "QuickBooks"),
      none("quickbooks", "https://qbo.intuit.com/app/invoice?txnId=123", "QuickBooks"),

      place("coinbase", "https://www.coinbase.com/price/bitcoin", "Bitcoin Price, BTC Price, Live Charts, and Marketcap", "Asset", "Bitcoin"),
      place("coinbase", "https://www.coinbase.com/price/usd-coin", "Coinbase", "Asset", "Usd coin"),
      place("coinbase", "https://www.coinbase.com/advanced-trade/spot/BTC-USD", "Coinbase", "Market", "BTC-USD"),
      none("coinbase", "https://www.coinbase.com/home", "Coinbase"),

      place("amazon", "https://www.amazon.com/Apple-AirPods-Pro-2-Wireless/dp/B0D1XD1ZV3/ref=sr_1_1?crid=abc&keywords=airpods",
            "Amazon.com: Apple AirPods Pro 2 Wireless Earbuds : Electronics", "Product", "Apple AirPods Pro 2 Wireless Earbuds",
            at: "https://www.amazon.com/dp/B0D1XD1ZV3"),
      place("amazon", "https://www.amazon.com/gp/product/B0D1XD1ZV3?th=1", "Amazon.com: Apple AirPods Pro 2 Wireless Earbuds : Electronics",
            "Product", "Apple AirPods Pro 2 Wireless Earbuds", at: "https://www.amazon.com/dp/B0D1XD1ZV3"),
      place("amazon", "https://www.amazon.com/Dew-Field-Notes/dp/0441172717", "Amazon.com", "Product", "Dew Field Notes", at: "https://www.amazon.com/dp/0441172717"),
      none("amazon", "https://www.amazon.com/gp/css/order-history", "Your Orders"),
      none("amazon", "https://www.amazon.com/s?k=airpods", "Amazon.com : airpods"),
    ])
  }

  func testReadingApps() {
    check([
      place("medium", "https://medium.com/@ev/welcome-to-medium-9e53ca408c48?source=home", "Welcome to Medium | by Ev Williams | Medium",
            "Article", "Welcome to Medium", "Ev Williams", at: "https://medium.com/@ev/welcome-to-medium-9e53ca408c48"),
      place("medium", "https://medium.com/netflix-techblog/how-we-ship-0123456789ab", "How we ship | by Netflix Technology Blog | Netflix TechBlog | Medium",
            "Article", "How we ship", "Netflix Technology Blog"),
      place("medium", "https://medium.com/@ev", "Ev Williams – Medium", "Author", "Ev Williams"),
      place("medium", "https://medium.com/netflix-techblog", "Netflix TechBlog – Medium", "Publication", "Netflix TechBlog"),
      none("medium", "https://medium.com/me/stories/drafts", "Your stories – Medium"),
      none("medium", "https://medium.com/tag/swift", "The most insightful stories about Swift – Medium"),

      place("substack", "https://astralcodexten.substack.com/", "Astral Codex Ten | Scott Alexander | Substack", "Publication", "Astral Codex Ten",
            at: "https://astralcodexten.substack.com"),
      place("substack", "https://astralcodexten.substack.com/p/the-colors-of-her-coat?utm_source=post", "The Colors Of Her Coat - by Scott Alexander - Astral Codex Ten",
            "Post", "The Colors Of Her Coat", "Scott Alexander", at: "https://astralcodexten.substack.com/p/the-colors-of-her-coat"),
      place("substack", "https://substack.com/@astralcodexten", "Scott Alexander | Substack", "Profile", "Scott Alexander"),
      place("substack", "https://substack.com/home/post/p-159012345", "The Colors Of Her Coat - by Scott Alexander", "Post", "The Colors Of Her Coat",
            "Scott Alexander"),
      none("substack", "https://substack.com/inbox", "Inbox | Substack"),
      none("substack", "https://astralcodexten.substack.com/archive", "Archive - Astral Codex Ten"),

      place("feedly", "https://feedly.com/i/subscription/feed%2Fhttps%3A%2F%2Fwww.theverge.com%2Frss%2Findex.xml", "The Verge", "Feed", "The Verge"),
      place("feedly", "https://feedly.com/i/subscription/feed%2Fhttps%3A%2F%2Fwww.theverge.com%2Frss%2Findex.xml", "Feedly", "Feed", "theverge.com"),
      place("feedly", "https://feedly.com/i/collection/content/user/0a1b2c3d-4e5f-6789-abcd-ef0123456789/category/Tech", "Feedly", "Folder", "Tech"),
      place("feedly", "https://feedly.com/i/board/content/user/0a1b2c3d-4e5f-6789-abcd-ef0123456789/tag/0f0f0f0f-1111-2222-3333-444444444444",
            "Browser news", "Board", "Browser news"),
      none("feedly", "https://feedly.com/i/my", "Today"),
      none("feedly", "https://feedly.com/i/saved", "Read Later"),

      place("readwise reader", "https://read.readwise.io/new/read/01jc5abcdefghjkmnpqrstvwxy", "How browsers work | Reader", "Document", "How browsers work",
            at: "https://read.readwise.io/read/01jc5abcdefghjkmnpqrstvwxy"),
      none("readwise reader", "https://read.readwise.io/later", "Reader"),
      none("readwise reader", "https://read.readwise.io/new/read/01jc5abcdefghjkmnpqrstvwxy", "Reader"),

      place("google news", "https://news.google.com/topics/CAAqJggKIiBDQkFTRWdvSUwyMHZNRGRqTVhZU0FtVnVHZ0pWVXlnQVAB?hl=en-US&gl=US&ceid=US:en",
            "Google News - Technology - Latest", "Topic", "Technology",
            at: "https://news.google.com/topics/CAAqJggKIiBDQkFTRWdvSUwyMHZNRGRqTVhZU0FtVnVHZ0pWVXlnQVAB"),
      place("google news", "https://news.google.com/publications/CAAqBwgKMKHL9QowkqbaAg?hl=en-US", "Google News - The Verge", "Source", "The Verge",
            at: "https://news.google.com/publications/CAAqBwgKMKHL9QowkqbaAg"),
      none("google news", "https://news.google.com/publications/CAAqBwgKMKHL9QowkqbaAg", "Google News"),
      none("google news", "https://news.google.com/foryou?hl=en-US", "Google News - For you"),
    ])
  }

  /// The views of one place are one row, with their use added up.
  func testAPlacesAddressesMerge() {
    let videos = AppScopes.places(appID: "youtube", history: [
      entry("https://www.youtube.com/watch?v=dQw4w9WgXcQ", "Never Gonna Give You Up - YouTube", score: 300),
      entry("https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=42s", "(1) Never Gonna Give You Up - YouTube", score: 100),
      entry("https://m.youtube.com/watch?v=dQw4w9WgXcQ&list=PLabc", "Never Gonna Give You Up - YouTube", score: 50),
    ], tabs: [])
    XCTAssertEqual(videos.map(\.score), [450])
    let profiles = AppScopes.places(appID: "x", history: [
      entry("https://twitter.com/NASA", "NASA (@NASA) / Twitter", score: 200),
      entry("https://x.com/NASA/media", "NASA (@NASA) / X", score: 100),
      entry("https://x.com/home", "Home / X", score: 900),
    ], tabs: [])
    XCTAssertEqual(profiles.map(\.url.absoluteString), ["https://x.com/NASA"])
    XCTAssertEqual(profiles.first?.score, 300)
  }

  /// Every app of the six categories has its own scope (GitHub's is with the first four), each for a catalog app, with
  /// a search that takes what's typed and a few actions.
  func testEveryAppOfTheSixCategoriesHasItsOwnScope() {
    let categories: Set<FavoriteCatalog.Category> = [.developer, .ai, .social, .media, .money, .reading]
    let apps = FavoriteCatalog.all.filter { categories.contains($0.category) && $0.id != "github" }
    XCTAssertEqual(Set(AppScopes.moreScopes.map(\.appID)), Set(apps.map(\.id)))
    XCTAssertEqual(AppScopes.moreScopes.count, apps.count, "one scope an app")
    for scope in AppScopes.moreScopes {
      XCTAssertFalse(scope.kinds.isEmpty, scope.appID)
      XCTAssertLessThanOrEqual(scope.kinds.count, 4, scope.appID)
      XCTAssertEqual(Set(scope.kinds).count, scope.kinds.count, scope.appID)
      if let search = scope.search {
        XCTAssertTrue(search.hasPrefix("https://") && search.contains("[searchTerms]"), "\(scope.appID)'s search")
      }
      XCTAssertLessThanOrEqual(scope.actions.count, 3, scope.appID)
      for action in scope.actions {
        XCTAssertEqual(action.url.scheme, "https", "\(scope.appID): \(action.title)")
        XCTAssertFalse(action.title.isEmpty || action.symbol.isEmpty, scope.appID)
      }
      // An app's front page is never a place.
      if let home = AppScopes.app(id: scope.appID)?.url, home.path.count <= 1 {
        XCTAssertNil(scope.place(home, AppScopes.app(id: scope.appID)?.name ?? ""), "\(scope.appID)'s front page")
      }
    }
  }
}
