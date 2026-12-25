import Foundation
import Testing
@testable import Fast

/// Issue #1328: the words asked of a site and the sites learned from
/// OpenSearch belong to one profile, not to every profile on the Mac.
@MainActor @Suite(.serialized)
struct ScopeProfileTests {
    private func isolated(_ body: (UserDefaults, UUID, UUID) throws -> Void) throws {
        let suite = "scope-profile-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let a = UUID(), b = UUID()
        try Scopes.withSitesForTesting(defaults) { try body(defaults, a, b) }
    }

    /// Words asked in profile A are offered in A, and never in B or the
    /// original shared profile.
    @Test func wordsAskedInOneProfileAreNotOfferedInAnother() throws {
        try isolated { _, a, b in
            let youtube = try #require(Scopes.all(for: a).first { $0.id == "youtube.com" })
            Scopes.asked("some private query", of: youtube, profile: a)
            #expect(Scopes.recent(youtube, matching: "", profile: a) == ["some private query"])
            #expect(Scopes.recent(youtube, matching: "some", profile: a) == ["some private query"])
            #expect(Scopes.recent(youtube, matching: "", profile: b).isEmpty)
            #expect(Scopes.recent(youtube, matching: "some", profile: b).isEmpty)
            #expect(Scopes.recent(youtube, matching: "", profile: Space.firstID).isEmpty)
        }
    }

    /// A site learned under A is offered in A only.
    @Test func aSiteLearnedInOneProfileIsNotOfferedInAnother() throws {
        try isolated { _, a, b in
            let host = "learned-" + UUID().uuidString.lowercased().prefix(8) + ".invalid"
            let learned = Scope(id: host, name: "Learned site", template: "https://\(host)/?q=%s", learned: true)
            Scopes.addLearned(learned, profile: a)
            #expect(Scopes.all(for: a).contains { $0.id == host })
            #expect(Scopes.offer(for: "learned", ending: nil, profile: a)?.id == host)
            #expect(!Scopes.all(for: b).contains { $0.id == host })
            #expect(!Scopes.on(for: b).contains { $0.id == host })
            #expect(Scopes.offer(for: "learned", ending: nil, profile: b) == nil)
        }
    }

    /// Forgetting a learned site in A leaves B's copy alone.
    @Test func forgettingALearnedSiteInOneProfileLeavesTheOther() throws {
        try isolated { _, a, b in
            let host = "learned-" + UUID().uuidString.lowercased().prefix(8) + ".invalid"
            let learned = Scope(id: host, name: "Learned site", template: "https://\(host)/?q=%s", learned: true)
            Scopes.addLearned(learned, profile: a)
            Scopes.addLearned(learned, profile: b)
            Scopes.asked("kept in b", of: learned, profile: b)
            Scopes.asked("dropped in a", of: learned, profile: a)
            Scopes.forget(learned, profile: a)
            #expect(!Scopes.all(for: a).contains { $0.id == host })
            #expect(Scopes.all(for: b).contains { $0.id == host })
            #expect(Scopes.recent(learned, matching: "", profile: b) == ["kept in b"])
            #expect(Scopes.recent(learned, matching: "", profile: a).isEmpty)
        }
    }

    /// Adding a search at the address a profile learned replaces that
    /// learned entry instead of showing the search twice.
    @Test func addingASearchReplacesTheLearnedOneAtTheSameAddress() throws {
        try isolated { _, a, b in
            let host = "site-" + UUID().uuidString.lowercased().prefix(8) + ".invalid"
            let template = "https://\(host)/?q=%s"
            Scopes.addLearned(Scope(id: host, name: "Learned", template: template, learned: true), profile: b)
            let added = try #require(Scopes.add(name: "Mine", template: template, keyword: ""))
            #expect(Scopes.all(for: b).filter { $0.id == added.id }.count == 1)
            #expect(Scopes.all(for: b).filter { $0.host == host }.count == 1)
            #expect(Scopes.all(for: a).filter { $0.host == host }.count == 1)
            #expect(!Scopes.all(for: b).contains { $0.learned && $0.id == host })
        }
    }

    /// A search added by hand is shared by every profile, while what was
    /// asked of it stays that profile's.
    @Test func aSiteAddedByHandIsInEveryProfile() throws {
        try isolated { _, a, b in
            let host = "tools-" + UUID().uuidString.lowercased().prefix(8) + ".invalid"
            let added = try #require(Scopes.add(name: "Tools", template: "https://\(host)/?q=%s", keyword: ""))
            #expect(Scopes.all(for: a).contains { $0.id == added.id })
            #expect(Scopes.all(for: b).contains { $0.id == added.id })
            Scopes.asked("listed", of: added, profile: a)
            #expect(Scopes.recent(added, matching: "", profile: a) == ["listed"])
            #expect(Scopes.recent(added, matching: "", profile: b).isEmpty)
        }
    }
}
