import Foundation
import Testing
@testable import Fast

@Suite("LootProfileTests")
struct LootProfileTests {
    @MainActor @Test func keptForProfileFiltersByProfileAndMapsLegacyNilToFirstID() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("yab-loot-legacy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let file = folder.appendingPathComponent("downloads.json")
        let legacyJSON = """
        [
          {
            "name": "legacy.pdf",
            "from": "old.example",
            "path": "/tmp/legacy.pdf",
            "date": 0,
            "pageTitle": "Legacy Page"
          }
        ]
        """
        try Data(legacyJSON.utf8).write(to: file)

        let loot = Loot(file: file)
        let profileB = UUID()
        let keepA = Keep(name: "a.pdf", from: "a.example", path: "/tmp/a.pdf", date: Date(), profile: Space.firstID)
        let keepB = Keep(name: "b.pdf", from: "b.example", path: "/tmp/b.pdf", date: Date(), profile: profileB)
        loot.add(keepA)
        loot.add(keepB)

        #expect(loot.kept(for: Space.firstID).map(\.name) == ["a.pdf", "legacy.pdf"])
        #expect(loot.kept(for: profileB).map(\.name) == ["b.pdf"])
    }

    @MainActor @Test func addCapsAtFiftyEntriesPerProfile() {
        let loot = Loot(persist: false)
        let profileA = Space.firstID
        let profileB = UUID()
        let now = Date()

        for i in 0..<10 {
            loot.add(Keep(
                name: "b-\(i).txt",
                from: "b.example",
                path: "/tmp/cap-b-\(i).txt",
                date: now.addingTimeInterval(Double(i)),
                profile: profileB
            ))
        }
        for i in 0..<55 {
            loot.add(Keep(
                name: "a-\(i).txt",
                from: "a.example",
                path: "/tmp/cap-a-\(i).txt",
                date: now.addingTimeInterval(Double(100 + i)),
                profile: profileA
            ))
        }

        let keptA = loot.kept(for: profileA)
        let keptB = loot.kept(for: profileB)
        #expect(keptA.count == 50)
        #expect(keptA.first?.name == "a-54.txt")
        #expect(keptA.last?.name == "a-5.txt")
        #expect(keptB.count == 10)
        #expect(keptB.first?.name == "b-9.txt")
        #expect(keptB.last?.name == "b-0.txt")
    }

    @MainActor @Test func forgetAllForProfileOnlyRemovesThatProfile() {
        let loot = Loot(persist: false)
        let profileB = UUID()
        let profileC = UUID()

        loot.add(Keep(name: "legacy.pdf", from: "legacy.example", path: "/tmp/f-legacy.pdf", date: Date(), profile: nil))
        loot.add(Keep(name: "first.pdf", from: "first.example", path: "/tmp/f-first.pdf", date: Date(), profile: Space.firstID))
        loot.add(Keep(name: "b.pdf", from: "b.example", path: "/tmp/f-b.pdf", date: Date(), profile: profileB))
        loot.add(Keep(name: "c.pdf", from: "c.example", path: "/tmp/f-c.pdf", date: Date(), profile: profileC))

        loot.forgetAll(for: profileB)
        #expect(loot.kept(for: profileB).isEmpty)
        #expect(loot.kept(for: Space.firstID).map(\.name) == ["first.pdf", "legacy.pdf"])
        #expect(loot.kept(for: profileC).map(\.name) == ["c.pdf"])

        loot.forgetAll(for: Space.firstID)
        #expect(loot.kept(for: Space.firstID).isEmpty)
        #expect(loot.kept(for: profileC).map(\.name) == ["c.pdf"])
    }

    @MainActor @Test func eraseProfileRemovesOnlyDeletedProfileFromDisk() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("yab-loot-erase-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let file = folder.appendingPathComponent("downloads.json")
        let profileB = UUID()
        let entries = [
            Keep(name: "legacy.pdf", from: "a.example", path: "/tmp/e-legacy.pdf", date: Date(), profile: nil),
            Keep(name: "b.pdf", from: "b.example", path: "/tmp/e-b.pdf", date: Date(), profile: profileB)
        ]
        try JSONEncoder().encode(entries).write(to: file)

        Loot.erase(profile: profileB, file: file)
        let reloaded = Loot(file: file)
        #expect(reloaded.kept(for: profileB).isEmpty)
        #expect(reloaded.kept(for: Space.firstID).map(\.name) == ["legacy.pdf"])
    }

    @MainActor @Test func downloadItemsIsolatesProfilesAcrossSpaces() {
        let id = UUID()
        let browser = Browser(windowID: id)
        defer {
            Browser.placeMemo = nil
            try? FileManager.default.removeItem(at: Store.file("session-window-\(id.uuidString).json"))
        }

        let spaceA = Space(id: Space.firstID, name: "Personal", icon: "🏠", ownSignIns: false)
        let spaceB = Space(id: UUID(), name: "Work", icon: "💼", ownSignIns: true)
        browser.spaces = [spaceA, spaceB]
        browser.spaceID = spaceA.id

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("yab-loot-profile-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let fileA = folder.appendingPathComponent("personal-statement.pdf")
        let fileB = folder.appendingPathComponent("work-deck.pdf")
        try? Data("a".utf8).write(to: fileA)
        try? Data("b".utf8).write(to: fileB)

        let keepA = Keep(
            name: fileA.lastPathComponent,
            from: "bank.example",
            path: fileA.path,
            date: Date(),
            page: URL(string: "https://bank.example/statement"),
            pageTitle: "Private Statement",
            profile: spaceA.profileID
        )
        let keepB = Keep(
            name: fileB.lastPathComponent,
            from: "work.example",
            path: fileB.path,
            date: Date(),
            page: URL(string: "https://work.example/deck"),
            pageTitle: "Q4 Deck",
            profile: spaceB.profileID
        )
        browser.loot.add(keepA)
        browser.loot.add(keepB)
        defer {
            browser.loot.forget(keepA)
            browser.loot.forget(keepB)
        }

        browser.query.place = .downloads
        browser.query.placeFilter = 1
        Browser.placeMemo = nil

        let itemsA = browser.placeItems
        #expect(itemsA.map(\.title).contains("personal-statement.pdf"))
        #expect(!itemsA.map(\.title).contains("work-deck.pdf"))
        #expect(itemsA.first(where: { $0.title == "personal-statement.pdf" })?.source.contains("Private Statement") == true)

        browser.spaceID = spaceB.id
        let itemsB = browser.placeItems
        #expect(itemsB.map(\.title).contains("work-deck.pdf"))
        #expect(!itemsB.map(\.title).contains("personal-statement.pdf"))
        #expect(!itemsB.contains(where: { $0.source.contains("Private Statement") }))
    }
}
