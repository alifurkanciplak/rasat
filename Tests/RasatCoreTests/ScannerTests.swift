import Foundation
import Testing
@testable import RasatCore

@Suite struct ScannerTests {
    /// Builds a folder with a clone, a hard link, a symbolic link and a sparse file, like the cases that fool naive tools.
    func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("rasat-scan-\(UUID().uuidString)").resolvingSymlinksInPath()
        let sub = root.appendingPathComponent("alt/derin")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let original = root.appendingPathComponent("a.mov")
        try Data((0..<5_242_880).map { UInt8(truncatingIfNeeded: $0 &* 31) }).write(to: original)
        #expect(clonefile(original.path, sub.appendingPathComponent("klon.mov").path, 0) == 0)
        #expect(link(original.path, root.appendingPathComponent("sert.mov").path) == 0)
        #expect(symlink("/System", root.appendingPathComponent("kestirme").path) == 0)
        FileManager.default.createFile(atPath: root.appendingPathComponent("Docker.raw").path, contents: Data([1]))
        #expect(truncate(root.appendingPathComponent("Docker.raw").path, 200_000_000) == 0)
        try Data(repeating: 7, count: 1000).write(to: sub.appendingPathComponent("not.txt"))
        let app = root.appendingPathComponent("Deneme.app/Contents/Inner.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 9000).write(to: app.appendingPathComponent("bin.dylib"))
        return root
    }

    @Test func accountsForSharedAndSparseStorage() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        var result: ScanResult?
        for await update in DiskScanner.scan(root.path) { if case .finished(let r) = update { result = r } }
        let r = try #require(result)
        #expect(r.fileCount == 6)
        #expect(r.symlinks == 1)
        #expect(r.hardLinkDuplicates == 1)
        // Original, clone and hard link together occupy about one copy.
        #expect(r.cloneSavings == 5_242_880)
        #expect(r.allocated > 5_242_880 && r.allocated < 6_000_000)
        let sparse = try #require(r.specialFiles.first)
        #expect(sparse.name == "Docker.raw" && sparse.isSparse && sparse.logical == 200_000_000 && sparse.allocated < 1_000_000)
        #expect(r.apps.map { r.folders[$0].name } == ["Deneme.app"])
        #expect(r.items(in: 0).reduce(0) { $0 + $1.allocated } == r.allocated)
        let clone = r.files.first { $0.category == .video }
        #expect(clone.map { FileManager.default.fileExists(atPath: r.path(of: $0)) } == true)
        #expect(r.types.first?.category == .video)
    }

    @Test func reportsUnreadableTargets() async {
        var message: String?
        for await update in DiskScanner.scan("/var/root") { if case .failed(let m) = update { message = m } }
        #expect(message != nil)
    }

    @Test func cancellationStopsQuickly() async {
        let started = Date()
        let task = Task { for await update in DiskScanner.scan("/System/Library") { if case .finished = update { return true } }; return false }
        try? await Task.sleep(for: .milliseconds(100))
        task.cancel()
        #expect(await task.value == false)
        #expect(Date().timeIntervalSince(started) < 2)
    }
}
