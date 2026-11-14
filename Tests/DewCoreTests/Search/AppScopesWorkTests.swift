import XCTest
@testable import DewCore

@MainActor
final class AppScopesWorkTests: XCTestCase {
  private struct Sample {
    let app: String
    let address: String
    let title: String
    let kind: String
    let name: String
    let detail: String?
    let canonical: String
  }

  private let samples: [Sample] = [
    Sample(app: "discord", address: "https://discord.com/channels/123/456/789", title: "general - Team - Discord", kind: "Channel", name: "general", detail: "Team", canonical: "https://discord.com/channels/123/456"),
    Sample(app: "discord", address: "https://discord.com/channels/@me/456", title: "Jane - Discord", kind: "DM", name: "Jane", detail: nil, canonical: "https://discord.com/channels/@me/456"),
    Sample(app: "telegram", address: "https://web.telegram.org/k/#123456", title: "Jane - Telegram", kind: "Chat", name: "Jane", detail: nil, canonical: "https://web.telegram.org/k/#123456"),
    Sample(app: "messenger", address: "https://www.messenger.com/e2ee/t/123456", title: "Jane | Messenger", kind: "Chat", name: "Jane", detail: nil, canonical: "https://www.messenger.com/e2ee/t/123456"),
    Sample(app: "microsoft teams", address: "https://teams.microsoft.com/l/channel/19%3Aabc/General?groupId=group&tenantId=tenant", title: "General | Microsoft Teams", kind: "Channel", name: "General", detail: nil, canonical: "https://teams.microsoft.com/l/channel/19%3Aabc/General?groupId=group&tenantId=tenant"),
    Sample(app: "microsoft teams", address: "https://teams.microsoft.com/l/chat/19%3Aabc/conversations", title: "Jane | Microsoft Teams", kind: "Chat", name: "Jane", detail: nil, canonical: "https://teams.microsoft.com/l/chat/19%3Aabc/conversations"),
    Sample(app: "google chat", address: "https://chat.google.com/u/0/room/AAA", title: "Engineering - Google Chat", kind: "Space", name: "Engineering", detail: "0", canonical: "https://chat.google.com/u/0/room/AAA"),
    Sample(app: "google chat", address: "https://chat.google.com/u/1/dm/BBB", title: "Jane - Google Chat", kind: "DM", name: "Jane", detail: "1", canonical: "https://chat.google.com/u/1/dm/BBB"),
    Sample(app: "google meet", address: "https://meet.google.com/abc-defg-hij", title: "Meet - Standup", kind: "Meeting", name: "Standup", detail: nil, canonical: "https://meet.google.com/abc-defg-hij"),
    Sample(app: "zoom", address: "https://zoom.us/j/123456789?pwd=abc&utm_source=email", title: "Standup - Zoom", kind: "Meeting", name: "Standup", detail: nil, canonical: "https://zoom.us/j/123456789?pwd=abc"),
    Sample(app: "zoom", address: "https://zoom.us/my/team", title: "Team - Zoom", kind: "Room", name: "Team", detail: nil, canonical: "https://zoom.us/my/team"),
    Sample(app: "element", address: "https://app.element.io/#/room/!abc:matrix.org/$event", title: "Engineering | Element", kind: "Room", name: "Engineering", detail: "matrix.org", canonical: "https://app.element.io/#/room/!abc:matrix.org"),
    Sample(app: "gmail", address: "https://mail.google.com/mail/u/0/#inbox/18abcdef12345678", title: "Roadmap - jane@example.com - Gmail", kind: "Thread", name: "Roadmap", detail: "jane@example.com", canonical: "https://mail.google.com/mail/u/0/#all/18abcdef12345678"),
    Sample(app: "gmail", address: "https://mail.google.com/mail/u/0/#label/Work", title: "Work - jane@example.com - Gmail", kind: "Label", name: "Work", detail: "jane@example.com", canonical: "https://mail.google.com/mail/u/0/#label/Work"),
    Sample(app: "outlook", address: "https://outlook.live.com/mail/0/inbox/id/AAABBB", title: "Roadmap - Outlook", kind: "Message", name: "Roadmap", detail: nil, canonical: "https://outlook.live.com/mail/0/inbox/id/AAABBB"),
    Sample(app: "outlook", address: "https://outlook.office.com/mail/folders/AAABBB", title: "Work - Outlook", kind: "Folder", name: "Work", detail: nil, canonical: "https://outlook.office.com/mail/folders/AAABBB"),
    Sample(app: "google calendar", address: "https://calendar.google.com/calendar/u/0/r/eventedit/abc", title: "Standup - Google Calendar", kind: "Event", name: "Standup", detail: nil, canonical: "https://calendar.google.com/calendar/u/0/r/eventedit/abc"),
    Sample(app: "proton mail", address: "https://mail.proton.me/u/0/inbox/abc", title: "Roadmap | Proton Mail", kind: "Message", name: "Roadmap", detail: "0", canonical: "https://mail.proton.me/u/0/inbox/abc"),
    Sample(app: "proton mail", address: "https://mail.proton.me/u/0/label/abc", title: "Work | Proton Mail", kind: "Label", name: "Work", detail: "0", canonical: "https://mail.proton.me/u/0/label/abc"),
    Sample(app: "calendly", address: "https://calendly.com/jane/intro", title: "Intro - Calendly", kind: "Event type", name: "Intro", detail: "jane", canonical: "https://calendly.com/jane/intro"),
    Sample(app: "cal.com", address: "https://app.cal.com/event-types/123", title: "Intro - Cal.com", kind: "Event type", name: "Intro", detail: nil, canonical: "https://app.cal.com/event-types/123"),
    Sample(app: "google docs", address: "https://docs.google.com/document/d/abc/edit#gid=0", title: "Roadmap - Google Docs", kind: "Document", name: "Roadmap", detail: nil, canonical: "https://docs.google.com/document/d/abc"),
    Sample(app: "google sheets", address: "https://docs.google.com/spreadsheets/d/abc/edit#gid=0", title: "Roadmap - Google Sheets", kind: "Spreadsheet", name: "Roadmap", detail: nil, canonical: "https://docs.google.com/spreadsheets/d/abc"),
    Sample(app: "google slides", address: "https://docs.google.com/presentation/d/abc/edit#gid=0", title: "Roadmap - Google Slides", kind: "Presentation", name: "Roadmap", detail: nil, canonical: "https://docs.google.com/presentation/d/abc"),
    Sample(app: "google drive", address: "https://drive.google.com/file/d/abc/view", title: "Notes.pdf - Google Drive", kind: "File", name: "Notes.pdf", detail: nil, canonical: "https://drive.google.com/file/d/abc"),
    Sample(app: "google drive", address: "https://drive.google.com/drive/u/0/folders/abc", title: "Work - Google Drive", kind: "Folder", name: "Work", detail: nil, canonical: "https://drive.google.com/drive/u/0/folders/abc"),
    Sample(app: "dropbox", address: "https://www.dropbox.com/home/Work", title: "Work - Dropbox", kind: "Folder", name: "Work", detail: nil, canonical: "https://www.dropbox.com/home/Work"),
    Sample(app: "dropbox", address: "https://www.dropbox.com/scl/fi/abc/Notes.pdf?rlkey=secret&dl=0", title: "Notes.pdf - Dropbox", kind: "File", name: "Notes.pdf", detail: nil, canonical: "https://www.dropbox.com/scl/fi/abc/Notes.pdf?rlkey=secret"),
    Sample(app: "coda", address: "https://coda.io/d/Roadmap_dAbCd/Page_s123", title: "Roadmap - Coda", kind: "Document", name: "Roadmap", detail: nil, canonical: "https://coda.io/d/Roadmap_dAbCd"),
    Sample(app: "airtable", address: "https://airtable.com/appAbc/tblDef/viwGhi", title: "Tasks - Airtable", kind: "Table", name: "Tasks", detail: "appAbc", canonical: "https://airtable.com/appAbc/tblDef"),
    Sample(app: "airtable", address: "https://airtable.com/appAbc", title: "Roadmap - Airtable", kind: "Base", name: "Roadmap", detail: nil, canonical: "https://airtable.com/appAbc"),
    Sample(app: "evernote", address: "https://www.evernote.com/client/web?note=12345678-1234-1234-1234-123456789abc&view=card", title: "Roadmap - Evernote", kind: "Note", name: "Roadmap", detail: nil, canonical: "https://www.evernote.com/client/web?note=12345678-1234-1234-1234-123456789abc"),
    Sample(app: "craft", address: "https://docs.craft.do/editor/d/space123/doc456", title: "Roadmap - Craft", kind: "Document", name: "Roadmap", detail: "space123", canonical: "https://docs.craft.do/editor/d/space123/doc456"),
    Sample(app: "craft", address: "https://docs.craft.do/s/AbCd123", title: "Roadmap - Craft", kind: "Document", name: "Roadmap", detail: nil, canonical: "https://docs.craft.do/s/AbCd123"),
    Sample(app: "jira", address: "https://northwind.atlassian.net/browse/DEV-12?focusedCommentId=1", title: "DEV-12 Fix search - Jira", kind: "Issue", name: "DEV-12 Fix search", detail: "DEV", canonical: "https://northwind.atlassian.net/browse/DEV-12"),
    Sample(app: "jira", address: "https://northwind.atlassian.net/jira/software/projects/DEV/boards/12/backlog", title: "Development - Jira", kind: "Board", name: "Development", detail: "DEV", canonical: "https://northwind.atlassian.net/jira/software/projects/DEV/boards/12"),
    Sample(app: "asana", address: "https://app.asana.com/1/123/task/456", title: "Fix search - Asana", kind: "Task", name: "Fix search", detail: "123", canonical: "https://app.asana.com/1/123/task/456"),
    Sample(app: "asana", address: "https://app.asana.com/1/123/project/456/list", title: "Roadmap - Asana", kind: "Project", name: "Roadmap", detail: "123", canonical: "https://app.asana.com/1/123/project/456"),
    Sample(app: "trello", address: "https://trello.com/c/AbC123/12-fix-search", title: "Fix search - Trello", kind: "Card", name: "Fix search", detail: nil, canonical: "https://trello.com/c/AbC123"),
    Sample(app: "trello", address: "https://trello.com/b/AbC123/roadmap", title: "Roadmap | Trello", kind: "Board", name: "Roadmap", detail: nil, canonical: "https://trello.com/b/AbC123"),
    Sample(app: "clickup", address: "https://app.clickup.com/t/123/86abc", title: "Fix search | ClickUp", kind: "Task", name: "Fix search", detail: nil, canonical: "https://app.clickup.com/t/123/86abc"),
    Sample(app: "clickup", address: "https://app.clickup.com/123/v/li/456", title: "Roadmap | ClickUp", kind: "List", name: "Roadmap", detail: "123", canonical: "https://app.clickup.com/123/v/li/456"),
    Sample(app: "granola", address: "https://notes.granola.ai/d/0f3a9c2e-5b1d-4e7a-9c3f-2a1b0c9d8e7f?tab=transcript", title: "Pricing review - Granola", kind: "Note", name: "Pricing review", detail: nil, canonical: "https://notes.granola.ai/d/0f3a9c2e-5b1d-4e7a-9c3f-2a1b0c9d8e7f"),
    Sample(app: "granola", address: "https://notes.granola.ai/f/7c1e2d3f-4a5b-6c7d-8e9f-0a1b2c3d4e5f", title: "Customer calls - Granola", kind: "Folder", name: "Customer calls", detail: nil, canonical: "https://notes.granola.ai/f/7c1e2d3f-4a5b-6c7d-8e9f-0a1b2c3d4e5f"),
    Sample(app: "circleback", address: "https://circleback.ai/meetings/7Qx2Lm9Pz4?meetingName=Sam+%2F+Jo+weekly&senderName=Jo", title: "Sam / Jo weekly - Circleback", kind: "Meeting", name: "Sam / Jo weekly", detail: nil, canonical: "https://circleback.ai/meetings/7Qx2Lm9Pz4"),
    Sample(app: "otter", address: "https://otter.ai/u/AbC123xYz?view=summary", title: "Design review - Otter.ai", kind: "Conversation", name: "Design review", detail: nil, canonical: "https://otter.ai/u/AbC123xYz"),
    Sample(app: "fireflies", address: "https://app.fireflies.ai/view/Design-review::01JTZ6HB7A4YY5FMXHHWY8JVWN?ref=recap", title: "Design review - Fireflies", kind: "Meeting", name: "Design review", detail: nil, canonical: "https://app.fireflies.ai/view/Design-review::01JTZ6HB7A4YY5FMXHHWY8JVWN"),
    Sample(app: "fathom", address: "https://fathom.video/calls/412345678", title: "Intro call - Fathom", kind: "Call", name: "Intro call", detail: nil, canonical: "https://fathom.video/calls/412345678"),
    Sample(app: "tl;dv", address: "https://tldv.io/app/meetings/65f1a2b3c4d5e6f7a8b9c0d1", title: "Planning - Q3 | tl;dv", kind: "Meeting", name: "Planning - Q3", detail: nil, canonical: "https://tldv.io/app/meetings/65f1a2b3c4d5e6f7a8b9c0d1"),
    Sample(app: "monday.com", address: "https://northwind.monday.com/boards/123/pulses/456", title: "Fix search - monday.com", kind: "Item", name: "Fix search", detail: "123", canonical: "https://northwind.monday.com/boards/123/pulses/456"),
    Sample(app: "monday.com", address: "https://northwind.monday.com/boards/123/views/456", title: "Roadmap - monday.com", kind: "Board", name: "Roadmap", detail: nil, canonical: "https://northwind.monday.com/boards/123"),
    Sample(app: "todoist", address: "https://app.todoist.com/app/task/fix-search-abc123", title: "Fix search - Todoist", kind: "Task", name: "Fix search", detail: nil, canonical: "https://app.todoist.com/app/task/fix-search-abc123"),
    Sample(app: "todoist", address: "https://app.todoist.com/app/project/roadmap-abc123", title: "Roadmap - Todoist", kind: "Project", name: "Roadmap", detail: nil, canonical: "https://app.todoist.com/app/project/roadmap-abc123"),
    Sample(app: "basecamp", address: "https://3.basecamp.com/123/buckets/456/todos/789", title: "Fix search - Basecamp", kind: "To-do", name: "Fix search", detail: "123", canonical: "https://3.basecamp.com/123/buckets/456/todos/789"),
    Sample(app: "basecamp", address: "https://3.basecamp.com/123/projects/456", title: "Roadmap - Basecamp", kind: "Project", name: "Roadmap", detail: "123", canonical: "https://3.basecamp.com/123/projects/456"),
    Sample(app: "attio", address: "https://app.attio.com/northwind/companies/record/abc-123", title: "Acme - Attio", kind: "Record", name: "Acme", detail: "northwind", canonical: "https://app.attio.com/northwind/companies/record/abc-123"),
    Sample(app: "attio", address: "https://app.attio.com/northwind/lists/abc-123", title: "Customers - Attio", kind: "List", name: "Customers", detail: "northwind", canonical: "https://app.attio.com/northwind/lists/abc-123"),
    Sample(app: "hubspot", address: "https://app.hubspot.com/contacts/123/record/0-1/456", title: "Acme - HubSpot", kind: "Contact", name: "Acme", detail: "123", canonical: "https://app.hubspot.com/contacts/123/record/0-1/456"),
    Sample(app: "hubspot", address: "https://app.hubspot.com/contacts/123/record/0-2/456", title: "Acme - HubSpot", kind: "Company", name: "Acme", detail: "123", canonical: "https://app.hubspot.com/contacts/123/record/0-2/456"),
    Sample(app: "hubspot", address: "https://app.hubspot.com/contacts/123/record/0-3/456", title: "Acme - HubSpot", kind: "Deal", name: "Acme", detail: "123", canonical: "https://app.hubspot.com/contacts/123/record/0-3/456"),
    Sample(app: "intercom", address: "https://app.intercom.com/a/inbox/abc/inbox/shared/all/conversation/123", title: "Billing question - Intercom", kind: "Conversation", name: "Billing question", detail: "abc", canonical: "https://app.intercom.com/a/inbox/abc/inbox/shared/all/conversation/123"),
    Sample(app: "intercom", address: "https://app.intercom.com/a/apps/abc/users/123", title: "Jane - Intercom", kind: "Contact", name: "Jane", detail: "abc", canonical: "https://app.intercom.com/a/apps/abc/users/123"),
    Sample(app: "figma", address: "https://www.figma.com/design/abc/Roadmap?node-id=1", title: "Roadmap – Figma", kind: "Design", name: "Roadmap", detail: nil, canonical: "https://www.figma.com/design/abc"),
    Sample(app: "figma", address: "https://www.figma.com/board/abc/Roadmap?node-id=1", title: "Roadmap – Figma", kind: "Board", name: "Roadmap", detail: nil, canonical: "https://www.figma.com/board/abc"),
    Sample(app: "figma", address: "https://www.figma.com/slides/abc/Roadmap?node-id=1", title: "Roadmap – Figma", kind: "Presentation", name: "Roadmap", detail: nil, canonical: "https://www.figma.com/slides/abc"),
    Sample(app: "canva", address: "https://www.canva.com/design/DAAbc/token/edit", title: "Roadmap - Canva", kind: "Design", name: "Roadmap", detail: nil, canonical: "https://www.canva.com/design/DAAbc/token/edit"),
    Sample(app: "framer", address: "https://framer.com/projects/Roadmap--abc123", title: "Roadmap – Framer", kind: "Project", name: "Roadmap", detail: nil, canonical: "https://framer.com/projects/Roadmap--abc123"),
    Sample(app: "miro", address: "https://miro.com/app/board/uXjABC=/?moveToWidget=123", title: "Roadmap - Miro", kind: "Board", name: "Roadmap", detail: nil, canonical: "https://miro.com/app/board/uXjABC="),
    Sample(app: "webflow", address: "https://webflow.com/design/roadmap?locale=en", title: "Roadmap - Webflow", kind: "Site", name: "Roadmap", detail: nil, canonical: "https://webflow.com/design/roadmap"),
    Sample(app: "pitch", address: "https://app.pitch.com/app/presentation/abc-123/def-456", title: "Roadmap - Pitch", kind: "Presentation", name: "Roadmap", detail: nil, canonical: "https://app.pitch.com/app/presentation/abc-123"),
    Sample(app: "pitch", address: "https://app.pitch.com/app/folder/abc-123", title: "Work - Pitch", kind: "Folder", name: "Work", detail: nil, canonical: "https://app.pitch.com/app/folder/abc-123"),
    Sample(app: "whimsical", address: "https://whimsical.com/roadmap-123456789abcdef", title: "Roadmap - Whimsical", kind: "File", name: "Roadmap", detail: nil, canonical: "https://whimsical.com/roadmap-123456789abcdef"),
    Sample(app: "spline", address: "https://app.spline.design/file/12345678-1234-1234-1234-123456789abc", title: "Scene - Spline", kind: "Scene", name: "Scene", detail: nil, canonical: "https://app.spline.design/file/12345678-1234-1234-1234-123456789abc"),
    Sample(app: "dribbble", address: "https://dribbble.com/shots/123-Roadmap", title: "Roadmap by Jane - Dribbble", kind: "Shot", name: "Roadmap", detail: "Jane", canonical: "https://dribbble.com/shots/123-Roadmap"),
    Sample(app: "dribbble", address: "https://dribbble.com/jane", title: "Jane - Dribbble", kind: "Designer", name: "Jane", detail: nil, canonical: "https://dribbble.com/jane"),
    Sample(app: "excalidraw", address: "https://excalidraw.com/#room=abcdef123456789abcde,abcdefghijklmnopqrstuv", title: "Excalidraw", kind: "Room", name: "Room abcdef123456789abcde", detail: nil, canonical: "https://excalidraw.com/#room=abcdef123456789abcde,abcdefghijklmnopqrstuv"),
    Sample(app: "excalidraw", address: "https://excalidraw.com/#json=abcdef123456789abcde,abcdefghijklmnopqrstuv", title: "Roadmap - Excalidraw", kind: "Drawing", name: "Roadmap", detail: nil, canonical: "https://excalidraw.com/#json=abcdef123456789abcde,abcdefghijklmnopqrstuv"),
    Sample(app: "fastmail", address: "https://app.fastmail.com/mail/Inbox/Tabc123.Mdef456?u=abc", title: "Roadmap - Fastmail", kind: "Thread", name: "Roadmap", detail: "abc", canonical: "https://app.fastmail.com/mail/Inbox/Tabc123.Mdef456?u=abc"),
    Sample(app: "fastmail", address: "https://app.fastmail.com/mail/Work?u=abc", title: "Work - Fastmail", kind: "Folder", name: "Work", detail: "abc", canonical: "https://app.fastmail.com/mail/Work?u=abc"),
    Sample(app: "superhuman", address: "https://mail.superhuman.com/jane@example.com/thread/19a17be5b602488d", title: "Roadmap • jane@example.com", kind: "Thread", name: "Roadmap", detail: "jane@example.com", canonical: "https://mail.superhuman.com/jane@example.com/thread/19a17be5b602488d"),
    Sample(app: "superhuman", address: "https://mail.superhuman.com/jane@example.com/label/Work", title: "Work • jane@example.com", kind: "Label", name: "Work", detail: "jane@example.com", canonical: "https://mail.superhuman.com/jane@example.com/label/Work"),
    Sample(app: "zoom", address: "https://zoom.us/j/987654321", title: "Join our Cloud HD Video Meeting - Zoom", kind: "Meeting", name: "987654321", detail: nil, canonical: "https://zoom.us/j/987654321"),
    Sample(app: "google docs", address: "https://docs.google.com/document/d/quarterly/edit", title: "Roadmap - Q3 - Google Docs", kind: "Document", name: "Roadmap - Q3", detail: nil, canonical: "https://docs.google.com/document/d/quarterly"),
    Sample(app: "outlook", address: "https://outlook.office.com/mail/inbox/id/AA%2FBB%3D", title: "Roadmap - Outlook", kind: "Message", name: "Roadmap", detail: nil, canonical: "https://outlook.office.com/mail/inbox/id/AA%2FBB%3D"),
    Sample(app: "google docs", address: "https://docs.google.com/document/d/e/2PACXabc/pub?embedded=true", title: "Roadmap - Google Docs", kind: "Document", name: "Roadmap", detail: nil, canonical: "https://docs.google.com/document/d/e/2PACXabc/pub"),
  ]

  func testPlacesFromHistoryAndOpenPages() {
    for sample in samples {
      let url = URL(string: sample.address)!
      let history = HistoryEntry(url: url, lastVisitTitle: sample.title, visitScore: 100, lastVisit: Date())
      let places = AppScopes.places(appID: sample.app, history: [history], tabs: [])
      XCTAssertEqual(places.count, 1, sample.address)
      guard let place = places.first else { continue }
      XCTAssertEqual(place.kind, sample.kind, sample.address)
      XCTAssertEqual(place.name, sample.name, sample.address)
      XCTAssertEqual(place.detail, sample.detail, sample.address)
      XCTAssertEqual(place.url.absoluteString, sample.canonical, sample.address)
      let tab = TabSummary(workspaceID: UUID(), title: sample.title, url: url, lastAccessed: Date())
      let open = AppScopes.places(appID: sample.app, history: [history], tabs: [tab])
      XCTAssertEqual(open.count, 1, sample.address)
      XCTAssertEqual(open.first?.isOpen, true, sample.address)
      XCTAssertEqual(open.first?.score, 100, sample.address)
    }
  }

  func testSettingsLoginSearchAndMarketingAreRejected() {
    for app in Set(samples.map(\.app)) {
      let sample = samples.first { $0.app == app }!
      for path in ["/settings", "/login", "/pricing", "/search"] {
        var components = URLComponents(string: sample.address)!
        components.path = path; components.query = nil; components.fragment = nil
        let history = HistoryEntry(url: components.url!, lastVisitTitle: "Settings", visitScore: 100, lastVisit: Date())
        XCTAssertTrue(AppScopes.places(appID: app, history: [history], tabs: []).isEmpty, "\(app): \(path)")
      }
    }
  }

  func testEveryDeclaredKindHasASample() {
    for scope in AppScopes.workScopes {
      XCTAssertEqual(Set(samples.filter { $0.app == scope.appID }.map(\.kind)), Set(scope.kinds), scope.appID)
    }
  }
}
