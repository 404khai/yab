import Foundation
import CryptoKit
import Testing
@testable import Fast

struct ChromiumExtensionPackagesTests {
    private let id = "dbepggeogbaibhgnhhndojpepiihcmeb"
    private static let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("evals/extensions/frozen-vimium/dbepggeogbaibhgnhhndojpepiihcmeb-3198c26aa719be462dea585050fbed9b8b80628d57ea88a113babf5334c5517c.crx")
    private static var hasFixture: Bool { FileManager.default.fileExists(atPath: fixture.path) }

    @Test(.enabled(if: Self.hasFixture, "Requires private evals/extensions/frozen-vimium fixture"))
    func signedPackageRetainsStoreIdentity() throws {
        let crx = try Data(contentsOf: Self.fixture)
        let package = try Crx.verifiedPackage(crx, id: id)
        #expect(Crx.letters(Array(SHA256.hash(data: package.publicKey).prefix(16))) == id)
        #expect(package.zip == (try Crx.verifiedZip(crx, id: id)))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("native-package-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = try ChromiumExtensionPackages.prepare(crx, id: id, root: root)
        let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("manifest.json"))) as! [String: Any]
        #expect(manifest["key"] as? String == package.publicKey.base64EncodedString())
        #expect(manifest["name"] as? String == "Vimium")
        #expect(try ChromiumExtensionPackages.prepare(crx, id: id, root: root) == folder)
    }

    @Test(.enabled(if: Self.hasFixture, "Requires private evals/extensions/frozen-vimium fixture"))
    func tamperingAndWrongIDNeverCreateAnInstallFolder() throws {
        let original = try Data(contentsOf: Self.fixture)
        var tampered = original
        tampered[tampered.count - 1] ^= 1
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("native-package-refused-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for (bytes, requestedID) in [(tampered, id), (original, String(repeating: "a", count: 32))] {
            do {
                _ = try ChromiumExtensionPackages.prepare(bytes, id: requestedID, root: root)
                Issue.record("An unauthenticated package was accepted")
            } catch { #expect(error is Crx.Refused) }
            #expect(!FileManager.default.fileExists(atPath: root.path))
        }
    }

    @Test func removalDropsOnlyTheRemovedExtensionsPackages() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("native-package-remove-" + UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let digest = String(repeating: "a", count: 64)
        let other = String(repeating: "b", count: 32)
        try files.createDirectory(at: root.appendingPathComponent("\(id)/\(digest)"), withIntermediateDirectories: true)
        try Data("crx".utf8).write(to: root.appendingPathComponent("\(id)/\(digest).crx"))
        try files.createDirectory(at: root.appendingPathComponent("Unpacked/\(id)"), withIntermediateDirectories: true)
        try files.createDirectory(at: root.appendingPathComponent(other), withIntermediateDirectories: true)

        for refused in ["not-an-id", String(repeating: "z", count: 32), String(repeating: "a", count: 31)] {
            #expect(throws: Crx.Refused.self) { try ChromiumExtensionPackages.remove(refused, root: root) }
        }
        #expect(files.fileExists(atPath: root.appendingPathComponent(id).path))

        try ChromiumExtensionPackages.remove(id, root: root)
        #expect(!files.fileExists(atPath: root.appendingPathComponent(id).path))
        #expect(files.fileExists(atPath: root.appendingPathComponent(other).path))
        #expect(files.fileExists(atPath: root.appendingPathComponent("Unpacked/\(id)").path))
    }

    @Test @MainActor @available(macOS 15.4, *)
    func anotherSignInsPackageSurvivesRemoval() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("native-package-sign-in-" + UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let letters = Array("abcdefghijklmnop")
        let kept = String((0..<32).map { _ in letters.randomElement()! })
        let signIn = UUID(), other = UUID()
        let list = Extensions.list(of: other)
        try files.createDirectory(at: list.deletingLastPathComponent(), withIntermediateDirectories: true)
        let item = Installed(id: kept, name: "Kept", version: "1", enabled: true, fromStore: true, permissions: [])
        try JSONEncoder().encode([item]).write(to: list)
        defer { try? files.removeItem(at: list) }
        try files.createDirectory(at: root.appendingPathComponent(kept), withIntermediateDirectories: true)

        Extensions.reclaimChromiumPackages(kept, signIn: signIn, root: root)
        #expect(files.fileExists(atPath: root.appendingPathComponent(kept).path))

        try files.removeItem(at: list)
        Extensions.reclaimChromiumPackages(kept, signIn: signIn, root: root)
        #expect(!files.fileExists(atPath: root.appendingPathComponent(kept).path))
    }

    @Test @MainActor @available(macOS 15.4, *)
    func aReviewHoldsThePackageUntilItLetsGo() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("native-package-review-" + UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let letters = Array("abcdefghijklmnop")
        let id = String((0..<32).map { _ in letters.randomElement()! })
        let folder = root.appendingPathComponent(id)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let staging = Extensions.folder.appendingPathComponent(".staging-\(id)")
        try files.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: staging) }

        Extensions.reclaimChromiumPackages(id, signIn: UUID(), root: root)
        #expect(files.fileExists(atPath: folder.path))

        try files.removeItem(at: staging)
        for _ in 0..<50 where files.fileExists(atPath: folder.path) {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(!files.fileExists(atPath: folder.path))
    }

    @Test func theStoreIsAskedAsThePinnedEngine() throws {
        let fetch = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("scripts/cef/fetch.sh")
        let script = try String(contentsOf: fetch, encoding: .utf8)
        let pin = try #require(script.firstMatch(of: #/VERSION = '[^']*chromium-([0-9.]+)'/#))
        #expect(ChromiumExtensionPackages.engineVersion == String(pin.1))
    }
}
