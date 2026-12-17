import Foundation
import GRDB
import XCTest
@testable import DewCore

/// The whole schema a new database gets (`AppDatabase.migrator`, every table, index, trigger and default), pinned: a
/// historical migration's body may be rewritten only so that a new database ends exactly as before (`DataFormat`'s
/// rule). Taken from the migrations as they were before their bodies gave Dew Agent's names directly, with one planned
/// difference: the drawn symbols' maker default, now `dewAgent`. With `DEW_SCHEMA_DUMP` set, the schema is also written
/// to that file.
final class FreshSchemaTests: XCTestCase {
  /// Every object's SQL, by type and name.
  static func dump(_ db: Database) throws -> String {
    try Row.fetchAll(db, sql: "SELECT type, name, tbl_name, sql FROM sqlite_master WHERE sql IS NOT NULL ORDER BY type, name")
      .map { row -> String in
        let type: String = row["type"], name: String = row["name"], table: String = row["tbl_name"], sql: String = row["sql"]
        return "\(type) \(name) on \(table)\n\(sql)\n"
      }.joined(separator: "\n")
  }

  func testANewDatabaseHasTheSchemaItAlwaysHad() throws {
    let database = try AppDatabase.inMemory()
    let schema = try database.writer.read { try Self.dump($0) }.trimmingCharacters(in: .newlines)
    if let path = ProcessInfo.processInfo.environment["DEW_SCHEMA_DUMP"] {
      try schema.write(to: URL(fileURLWithPath: path), atomically: true, encoding: .utf8)
    }
    let lines = schema.components(separatedBy: "\n"), golden = Self.golden.components(separatedBy: "\n")
    if let i = zip(lines, golden).enumerated().first(where: { $0.element.0 != $0.element.1 })?.offset {
      XCTFail("line \(i + 1) differs:\n  now:    \(lines[i])\n  pinned: \(golden[i])")
    }
    XCTAssertEqual(lines.count, golden.count, "as many lines as pinned")
  }

  static let golden = #"""
index agentThreadEvent_on_threadId on agentThreadEvent
CREATE INDEX "agentThreadEvent_on_threadId" ON "agentThreadEvent"("threadId")

index bookmark_on_parentId_sortKey on bookmark
CREATE INDEX "bookmark_on_parentId_sortKey" ON "bookmark"("parentId", "sortKey")

index divider_on_folderId on divider
CREATE INDEX "divider_on_folderId" ON "divider"("folderId")

index folder_on_workspaceId on folder
CREATE INDEX "folder_on_workspaceId" ON "folder"("workspaceId")

index historyItem_on_host on historyItem
CREATE INDEX "historyItem_on_host" ON "historyItem"("host")

index historyItem_on_lastVisitAt on historyItem
CREATE INDEX "historyItem_on_lastVisitAt" ON "historyItem"("lastVisitAt")

index historyItem_on_visitCountScore_id on historyItem
CREATE INDEX "historyItem_on_visitCountScore_id" ON "historyItem"("visitCountScore" DESC, "id")

index historyVisit_on_itemId on historyVisit
CREATE INDEX "historyVisit_on_itemId" ON "historyVisit"("itemId")

index historyVisit_on_itemId_visitedAt_id on historyVisit
CREATE INDEX "historyVisit_on_itemId_visitedAt_id" ON "historyVisit"("itemId", "visitedAt", "id")

index historyVisit_on_synced on historyVisit
CREATE INDEX "historyVisit_on_synced" ON "historyVisit"("synced", "visitedAt")

index historyVisit_on_uuid on historyVisit
CREATE UNIQUE INDEX "historyVisit_on_uuid" ON "historyVisit"("uuid")

index historyVisit_on_visitedAt on historyVisit
CREATE INDEX "historyVisit_on_visitedAt" ON "historyVisit"("visitedAt")

index tab_on_workspaceId on tab
CREATE INDEX "tab_on_workspaceId" ON "tab"("workspaceId")

index tab_on_workspace_sortKey on tab
CREATE INDEX "tab_on_workspace_sortKey" ON "tab"("workspaceId", "sortKey")

table agentThread on agentThread
CREATE TABLE "agentThread" ("id" TEXT PRIMARY KEY NOT NULL, "agentKind" TEXT NOT NULL, "agentName" TEXT NOT NULL, "title" TEXT, "sourceWorkspaceId" TEXT, "sourceProfileId" TEXT, "surface" TEXT NOT NULL, "tabId" TEXT, "folderId" TEXT, "sessionId" TEXT, "externalConversationId" TEXT, "executionMacId" TEXT, "createdAt" DATETIME NOT NULL, "lastMessageAt" DATETIME, "lastActivityAt" DATETIME, "readAt" DATETIME, "archivedAt" DATETIME, "state" TEXT NOT NULL DEFAULT 'idle', "runId" TEXT, "pendingRequest" TEXT, "transcript" TEXT, "titleSource" TEXT, "usedAt" DATETIME, "executionMacName" TEXT, "sourceIsPrivate" BOOLEAN, "remote" BOOLEAN, "leadId" TEXT)

table agentThreadEvent on agentThreadEvent
CREATE TABLE "agentThreadEvent" ("id" TEXT PRIMARY KEY NOT NULL, "threadId" TEXT NOT NULL REFERENCES "agentThread"("id") ON DELETE CASCADE, "kind" TEXT NOT NULL, "author" TEXT NOT NULL, "text" TEXT NOT NULL, "requestId" TEXT, "createdAt" DATETIME NOT NULL, "claimedAt" DATETIME, "delivery" TEXT, "deliveryNote" TEXT, "fromMac" TEXT, "dispatchedAt" DATETIME, "attachments" TEXT)

table appState on appState
CREATE TABLE "appState" ("key" TEXT PRIMARY KEY NOT NULL, "value" TEXT)

table bookmark on bookmark
CREATE TABLE "bookmark" ("id" TEXT PRIMARY KEY NOT NULL, "parentId" TEXT, "sortKey" DOUBLE NOT NULL DEFAULT 0, "kind" TEXT NOT NULL, "title" TEXT NOT NULL DEFAULT '', "url" TEXT, "icon" TEXT, "addedAt" DATETIME NOT NULL, "source" TEXT, "sourceId" TEXT, "keepsTitle" BOOLEAN NOT NULL DEFAULT 0)

table deletedProfile on deletedProfile
CREATE TABLE "deletedProfile" ("id" TEXT PRIMARY KEY NOT NULL)

table dewAgentContinuation on dewAgentContinuation
CREATE TABLE "dewAgentContinuation" ("threadId" TEXT NOT NULL, "sourceRunId" TEXT NOT NULL, "cutAt" DOUBLE NOT NULL, "state" TEXT NOT NULL, "successorRunId" TEXT, "body" TEXT NOT NULL, PRIMARY KEY ("threadId", "sourceRunId"))

table dewAgentRunJournal on dewAgentRunJournal
CREATE TABLE "dewAgentRunJournal" ("threadId" TEXT NOT NULL, "runId" TEXT NOT NULL, "seq" INTEGER NOT NULL, "kind" TEXT NOT NULL, "body" TEXT NOT NULL, PRIMARY KEY ("threadId", "runId", "seq"))

table dewAgentStepIntent on dewAgentStepIntent
CREATE TABLE "dewAgentStepIntent" ("threadId" TEXT NOT NULL, "runId" TEXT NOT NULL, "callId" TEXT NOT NULL, "body" TEXT NOT NULL, PRIMARY KEY ("threadId", "runId", "callId"))

table divider on divider
CREATE TABLE "divider" ("id" TEXT PRIMARY KEY NOT NULL, "folderId" TEXT NOT NULL REFERENCES "folder"("id") ON DELETE CASCADE, "sortKey" DOUBLE NOT NULL, "name" TEXT NOT NULL, "icon" TEXT, "collapsed" BOOLEAN NOT NULL DEFAULT 0, "anchorBefore" TEXT, "anchorAfter" TEXT)

table drawnSymbol on drawnSymbol
CREATE TABLE "drawnSymbol" ("id" TEXT PRIMARY KEY NOT NULL, "name" TEXT NOT NULL, "svg" TEXT NOT NULL, "format" INTEGER NOT NULL DEFAULT 1, "by" TEXT NOT NULL DEFAULT 'dewAgent', "createdAt" DOUBLE NOT NULL)

table favorite on favorite
CREATE TABLE "favorite" ("id" TEXT PRIMARY KEY NOT NULL, "scope" TEXT, "sortKey" DOUBLE NOT NULL, "url" TEXT, "title" TEXT, "overriddenTitle" TEXT, "faviconURL" TEXT, "lastAccessed" DATETIME, "createdAt" DATETIME NOT NULL, "originWorkspaceId" TEXT, "originPreviousTabId" TEXT, "originParentTabId" TEXT, "originPreviousSiblingId" TEXT, "pinned" BOOLEAN NOT NULL DEFAULT 0, "pinnedURL" TEXT, "dewAgentReport" TEXT, "overriddenTitleAddress" TEXT, "overriddenTitleFromVisit" BOOLEAN NOT NULL DEFAULT 0)

table folder on folder
CREATE TABLE "folder" ("id" TEXT PRIMARY KEY NOT NULL, "workspaceId" TEXT NOT NULL REFERENCES "workspace"("id") ON DELETE CASCADE, "sortKey" DOUBLE NOT NULL, "name" TEXT NOT NULL, "icon" TEXT, "collapsed" BOOLEAN NOT NULL DEFAULT 0, "anchorBefore" TEXT, "anchorAfter" TEXT, "pinned" BOOLEAN NOT NULL DEFAULT 0)

table grdb_migrations on grdb_migrations
CREATE TABLE grdb_migrations (identifier TEXT NOT NULL PRIMARY KEY)

table historyItem on historyItem
CREATE TABLE "historyItem" ("id" INTEGER PRIMARY KEY AUTOINCREMENT, "url" TEXT NOT NULL UNIQUE, "title" TEXT, "overriddenTitle" TEXT, "faviconURL" TEXT, "visitCountScore" DOUBLE NOT NULL DEFAULT 0, "visitCount" INTEGER NOT NULL DEFAULT 0, "lastVisitAt" DATETIME, "host" TEXT)

table historyItemFTS on historyItemFTS
CREATE VIRTUAL TABLE "historyItemFTS" USING fts5(title, url, overriddenTitle, tokenize='''unicode61''', content='historyItem', content_rowid='id')

table historyItemFTS_config on historyItemFTS_config
CREATE TABLE 'historyItemFTS_config'(k PRIMARY KEY, v) WITHOUT ROWID

table historyItemFTS_data on historyItemFTS_data
CREATE TABLE 'historyItemFTS_data'(id INTEGER PRIMARY KEY, block BLOB)

table historyItemFTS_docsize on historyItemFTS_docsize
CREATE TABLE 'historyItemFTS_docsize'(id INTEGER PRIMARY KEY, sz BLOB)

table historyItemFTS_idx on historyItemFTS_idx
CREATE TABLE 'historyItemFTS_idx'(segid, term, pgno, PRIMARY KEY(segid, term)) WITHOUT ROWID

table historyItemTag on historyItemTag
CREATE TABLE "historyItemTag" ("itemId" INTEGER NOT NULL REFERENCES "historyItem"("id") ON DELETE CASCADE, "tagId" TEXT NOT NULL REFERENCES "tag"("id") ON DELETE CASCADE, PRIMARY KEY ("itemId", "tagId"))

table historyVisit on historyVisit
CREATE TABLE "historyVisit" ("id" INTEGER PRIMARY KEY AUTOINCREMENT, "itemId" INTEGER NOT NULL REFERENCES "historyItem"("id") ON DELETE CASCADE, "visitedAt" DATETIME NOT NULL, "title" TEXT, "score" DOUBLE NOT NULL DEFAULT 100, "workspaceId" TEXT, "tabId" TEXT, "uuid" TEXT, "synced" BOOLEAN NOT NULL DEFAULT 0)

table linkRule on linkRule
CREATE TABLE "linkRule" ("id" TEXT PRIMARY KEY NOT NULL, "sortKey" DOUBLE NOT NULL, "match" TEXT NOT NULL, "text" TEXT NOT NULL, "workspaceId" TEXT NOT NULL)

table liveMeta on liveMeta
CREATE TABLE "liveMeta" ("key" TEXT PRIMARY KEY NOT NULL, "value" TEXT)

table liveRecord on liveRecord
CREATE TABLE "liveRecord" ("key" TEXT PRIMARY KEY NOT NULL, "base" TEXT, "pending" TEXT, "held" TEXT, "unapplied" BOOLEAN NOT NULL DEFAULT 0, "shown" TEXT)

table profile on profile
CREATE TABLE "profile" ("id" TEXT PRIMARY KEY NOT NULL, "sortKey" DOUBLE NOT NULL, "name" TEXT NOT NULL, "color" TEXT NOT NULL, "createdAt" DATETIME NOT NULL, "sites" TEXT)

table setting on setting
CREATE TABLE "setting" ("key" TEXT PRIMARY KEY NOT NULL, "value" TEXT)

table site on site
CREATE TABLE "site" ("host" TEXT PRIMARY KEY NOT NULL, "camera" TEXT, "microphone" TEXT, "location" TEXT, "notifications" TEXT, "autoPlay" TEXT, "adBlock" TEXT, "popOuts" TEXT, "zoomFactor" DOUBLE, "userAgent" TEXT, "openIn" TEXT, "engine" TEXT)

table sqlite_sequence on sqlite_sequence
CREATE TABLE sqlite_sequence(name,seq)

table tab on tab
CREATE TABLE "tab" ("id" TEXT PRIMARY KEY NOT NULL, "workspaceId" TEXT NOT NULL REFERENCES "workspace"("id") ON DELETE CASCADE, "sortKey" DOUBLE NOT NULL, "parentId" TEXT, "url" TEXT, "title" TEXT, "overriddenTitle" TEXT, "faviconURL" TEXT, "displayInSideView" BOOLEAN NOT NULL DEFAULT 0, "pinned" BOOLEAN NOT NULL DEFAULT 0, "pinnedURL" TEXT, "collapseChildren" BOOLEAN NOT NULL DEFAULT 0, "lastAccessed" DATETIME, "createdAt" DATETIME NOT NULL, "dewAgentReport" TEXT, "folderId" TEXT, "dividerId" TEXT, "overriddenTitleAddress" TEXT, "overriddenTitleFromVisit" BOOLEAN NOT NULL DEFAULT 0, "attachedTo" TEXT, "profileId" TEXT, "keepLoaded" BOOLEAN NOT NULL DEFAULT 0)

table tag on tag
CREATE TABLE "tag" ("id" TEXT PRIMARY KEY NOT NULL, "name" TEXT NOT NULL, "color" TEXT NOT NULL, "sortKey" DOUBLE NOT NULL DEFAULT 0)

table tweak on tweak
CREATE TABLE "tweak" ("id" TEXT PRIMARY KEY NOT NULL, "sortKey" DOUBLE NOT NULL, "recipe" TEXT NOT NULL, "isOn" BOOLEAN NOT NULL DEFAULT 1, "version" INTEGER NOT NULL DEFAULT 1, "versions" TEXT NOT NULL DEFAULT '[]', "source" TEXT NOT NULL DEFAULT '{}', "createdAt" DOUBLE NOT NULL, "updatedAt" DOUBLE NOT NULL)

table workspace on workspace
CREATE TABLE "workspace" ("id" TEXT PRIMARY KEY NOT NULL, "sortKey" DOUBLE NOT NULL DEFAULT 0, "title" TEXT, "icon" TEXT, "iconURL" TEXT, "isPrivate" BOOLEAN NOT NULL DEFAULT 0, "autoClosing" BOOLEAN NOT NULL DEFAULT 0, "archivedAt" DATETIME, "showBadge" BOOLEAN NOT NULL DEFAULT 0, "pinnedExtensionIds" TEXT, "activeExtensionIds" TEXT, "primaryTabId" TEXT, "secondaryTabId" TEXT, "createdAt" DATETIME NOT NULL, "profileId" TEXT, "theme" TEXT)

trigger __historyItemFTS_ad on historyItem
CREATE TRIGGER "__historyItemFTS_ad" AFTER DELETE ON "historyItem" BEGIN
    INSERT INTO "historyItemFTS"("historyItemFTS", "rowid", "title", "url", "overriddenTitle") VALUES('delete', old."id", old."title", old."url", old."overriddenTitle");
END

trigger __historyItemFTS_ai on historyItem
CREATE TRIGGER "__historyItemFTS_ai" AFTER INSERT ON "historyItem" BEGIN
    INSERT INTO "historyItemFTS"("rowid", "title", "url", "overriddenTitle") VALUES (new."id", new."title", new."url", new."overriddenTitle");
END

trigger __historyItemFTS_au on historyItem
CREATE TRIGGER "__historyItemFTS_au" AFTER UPDATE ON "historyItem" BEGIN
    INSERT INTO "historyItemFTS"("historyItemFTS", "rowid", "title", "url", "overriddenTitle") VALUES('delete', old."id", old."title", old."url", old."overriddenTitle");
    INSERT INTO "historyItemFTS"("rowid", "title", "url", "overriddenTitle") VALUES (new."id", new."title", new."url", new."overriddenTitle");
END
"""#
}
