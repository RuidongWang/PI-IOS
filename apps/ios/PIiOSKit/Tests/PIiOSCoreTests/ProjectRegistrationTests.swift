import XCTest
@testable import PIiOSCore

final class ProjectRegistrationTests: XCTestCase {
    func testRegistrationValidatesPathsAndNamesAndReconcilesProjectCounts() {
        XCTAssertNoThrow(try checkDirectoryBrowsingValidatesPathsAndResolvesParentAndName())
        checkNameSuggestionsRefreshOnlyForNewPathsAndUntouchedDrafts()
        checkDuplicateNameValidationUsesKnownPathOrServerReceipt()
        checkRegistrationUpdatesProjectsInPlaceWithAllSessionCounts()
    }

    private func checkDirectoryBrowsingValidatesPathsAndResolvesParentAndName() throws {
        let entries = ProjectDirectoryRules.entries(
            from: [
                .object([
                    "name": .string("alpha"),
                    "path": .string("/home/ubuntu/alpha"),
                ]),
                .object([
                    "name": .string("beta"),
                    "path": .string("/home/ubuntu/beta"),
                    "type": .string("directory"),
                ]),
                .object([
                    "name": .string("notes.txt"),
                    "path": .string("/home/ubuntu/notes.txt"),
                    "isDirectory": .bool(false),
                ]),
            ],
            currentPath: "/home/ubuntu"
        )

        XCTAssertEqual(entries.map(\.name), ["alpha", "beta", "notes.txt"])
        XCTAssertEqual(entries.map(\.isDirectory), [true, true, false])

        do {
            let entries = ProjectDirectoryRules.entries(
                from: [
                    .object(["name": .string("ok"), "path": .string("/srv/ok")]),
                    .object(["name": .string("../escape"), "path": .string("/srv/../escape")]),
                    .object(["name": .string("other"), "path": .string("/other")]),
                    .object(["name": .string("bad\nname"), "path": .string("/srv/bad\nname")]),
                ],
                currentPath: "/srv/"
            )
            XCTAssertEqual(entries.map(\.name), ["ok"])
        }

        XCTAssertEqual(ProjectDirectoryRules.parent(of: "/home/ubuntu/"), "/home")
        XCTAssertEqual(ProjectDirectoryRules.parent(of: "/home"), "/")
        XCTAssertNil(ProjectDirectoryRules.parent(of: "/"))
        XCTAssertEqual(ProjectDirectoryRules.defaultProjectName(for: "/home/ubuntu/"), "ubuntu")
        XCTAssertEqual(ProjectDirectoryRules.defaultProjectName(for: "/"), "root")

        let nested = try JSONDecoder().decode(
            RACPProjectBrowseResult.self,
            from: Data(
                #"{"path":"/home/ubuntu/projects","parent":"/home/ubuntu","entries":[]}"#.utf8
            )
        )
        let root = try JSONDecoder().decode(
            RACPProjectBrowseResult.self,
            from: Data(#"{"path":"/home/ubuntu","entries":[]}"#.utf8)
        )

        XCTAssertEqual(nested.parent, "/home/ubuntu")
        XCTAssertNil(root.parent)
    }

    private func checkNameSuggestionsRefreshOnlyForNewPathsAndUntouchedDrafts() {
        var draft = ProjectNameDraft()

        draft.suggestIfNeeded(for: "/srv/desktop/")
        XCTAssertEqual(draft.text, "desktop")
        XCTAssertEqual(draft.suggestedPath, "/srv/desktop")
        XCTAssertFalse(draft.isUserEdited)

        draft.suggestIfNeeded(for: "/srv/mobile")
        XCTAssertEqual(draft.text, "mobile")

        for (name, paths) in [("Team workspace", ["/srv/mobile", "/"]), ("  ", ["/srv/mobile"])] {
            var draft = ProjectNameDraft()
            draft.suggestIfNeeded(for: "/srv/desktop")
            draft.edit(name)
            for path in paths { draft.suggestIfNeeded(for: path) }
            XCTAssertEqual(draft.text, name, "edited name \(String(reflecting: name))")
            XCTAssertTrue(draft.isUserEdited)
        }
        XCTAssertEqual(
            ProjectRegistrationRules.validate(name: "  ", path: "/srv/mobile", existing: []),
            .emptyName
        )

        do {
            var draft = ProjectNameDraft()
            draft.suggestIfNeeded(for: "/srv/desktop")
            draft.edit("Custom")

            draft.suggestIfNeeded(for: "/srv/desktop/")

            XCTAssertEqual(draft.text, "Custom")
            XCTAssertEqual(draft.suggestedPath, "/srv/desktop")
        }
    }

    private func checkDuplicateNameValidationUsesKnownPathOrServerReceipt() {
        let known = [
            ProjectRegistrationTarget(projectId: "1", displayName: "Desktop", path: "/srv/desktop"),
            ProjectRegistrationTarget(projectId: "2", displayName: "Mobile"),
        ]
        let cases: [(name: String, path: String, issue: ProjectRegistrationIssue?)] = [
            (" Desktop ", "/srv/desktop/", nil),
            ("Desktop", "/srv/other", .duplicateName),
            ("  ", "/srv/new", .emptyName),
            ("Desktop", "/srv/bad\npath", .invalidPath),
            ("Desktop", "/" + String(repeating: "a", count: 4_096), .invalidPath),
        ]
        for (name, path, issue) in cases {
            let result = ProjectRegistrationRules.validate(name: name, path: path, existing: known)
            XCTAssertEqual(result, issue, "\(name) / \(path.prefix(30))")
        }

        // Only an unresolved conflict can be deferred to the server.
        let unknown = [ProjectRegistrationTarget(projectId: "1", displayName: "Desktop", path: nil)]
        XCTAssertEqual(ProjectRegistrationRules.validate(
            name: "Desktop", path: "/srv/other", existing: known, allowUnresolvedNameConflicts: true
        ), .duplicateName)
        XCTAssertNil(ProjectRegistrationRules.validate(
            name: "Desktop", path: "/srv/desktop", existing: unknown, allowUnresolvedNameConflicts: true
        ))
        XCTAssertTrue(ProjectRegistrationRules.hasUnresolvedNameConflict(name: "Desktop", existing: unknown))
        XCTAssertEqual(ProjectRegistrationRules.uniqueName(base: "Desktop", existing: unknown), "Desktop (2)")
        let second = ProjectRegistrationTarget(projectId: "2", displayName: "Desktop (2)", path: "/srv/desktop-2")
        XCTAssertEqual(ProjectRegistrationRules.uniqueName(base: "Desktop", existing: unknown + [second]), "Desktop (3)")
    }

    private func checkRegistrationUpdatesProjectsInPlaceWithAllSessionCounts() {
        let existing = [
            RACPProjectSummary(id: "one", label: "One", archived: false),
            RACPProjectSummary(id: "two", label: "Two", archived: false),
        ]
        let created = RACPProjectSummary(id: "three", label: "Three", archived: false)

        XCTAssertEqual(
            ProjectCatalogRules.upsert(created, in: existing),
            existing + [created]
        )
        let previous = [
            RACPProjectSummary(id: "one", label: "Old", archived: false),
            RACPProjectSummary(id: "two", label: "Two", archived: false),
        ]
        let refreshed = RACPProjectSummary(id: "one", label: "Updated", archived: true)

        XCTAssertEqual(
            ProjectCatalogRules.upsert(refreshed, in: previous),
            [refreshed, previous[1]]
        )

        let sessions = [
            RACPSessionSummary(id: "one", title: "One", projectId: "p1"),
            RACPSessionSummary(id: "two", title: "Two", projectId: "p1"),
            RACPSessionSummary(id: "other", title: "Other", projectId: "p2"),
        ]

        XCTAssertEqual(
            ProjectSessionRules.totalSessionCount(sessions, projectID: "p1"),
            2
        )
        XCTAssertEqual(
            ProjectSessionRules.totalSessionCount(
                sessions,
                projectID: "p1",
                excludingSessionIDs: ["two"]
            ),
            1
        )
        XCTAssertEqual(
            ProjectSessionRules.totalSessionCount(sessions, projectID: "empty"),
            0
        )
    }
}
