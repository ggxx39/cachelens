import Testing
import Foundation
@testable import CacheLensCore

@Suite("Restore, Snapshot & Process Detection")
struct RestoreAndSnapshotTests {

    private struct StubProcessChecker: ProcessChecking {
        let state: ProcessState
        func state(for toolId: String) -> ProcessState { state }
    }

    private func makeSafeItem(path: String, toolId: String = "cursor", bytes: UInt64 = 12) -> ScanItem {
        ScanItem(
            toolId: toolId,
            category: "caches",
            path: path,
            bytes: bytes,
            classification: Classification(
                type: .disposableCache,
                risk: .safe,
                deletionCostZH: "丢弃缓存",
                deletionCostEN: "Drop cache",
                recoveryHintZH: "废纸篓",
                recoveryHintEN: "Trash"
            )
        )
    }

    @Test("TrashCleaner.clean records trashedPath and restore puts file back to exact path")
    func cleanRecordsTrashedPathAndRestorePutBack() throws {
        let rawRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("cachelens-restore-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: rawRoot, withIntermediateDirectories: true)
        let root = rawRoot.resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: root) }

        let trash = root.appendingPathComponent(".Trash", isDirectory: true)
        let receiptsDir = root.appendingPathComponent("receipts", isDirectory: true)
        let subDir = root.appendingPathComponent("Library/Caches/Cursor/Cache", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        let target = subDir.appendingPathComponent("blob.bin")
        try Data("restore-payload".utf8).write(to: target)

        let store = ReceiptStore(directory: receiptsDir)
        let cleaner = TrashCleaner(
            trash: DirectoryTrash(trashDirectory: trash),
            receipts: store,
            processes: StubProcessChecker(state: .notRunning),
            homeURL: root
        )

        let entries = try cleaner.clean(items: [makeSafeItem(path: target.path, bytes: 15)])
        #expect(entries.count == 1)
        let trashedPath = try #require(entries[0].trashedPath)
        #expect(trashedPath == trash.appendingPathComponent("blob.bin").path)
        #expect(!FileManager.default.fileExists(atPath: target.path))
        #expect(FileManager.default.fileExists(atPath: trashedPath))

        // Remove parent directory too to verify restore recreates missing parents.
        try FileManager.default.removeItem(at: subDir)
        #expect(!FileManager.default.fileExists(atPath: subDir.path))

        let restoredURL = try cleaner.restore(entry: entries[0], allowedTrashRoot: trash)
        #expect(restoredURL.path == target.path)
        #expect(FileManager.default.fileExists(atPath: target.path))
        #expect(!FileManager.default.fileExists(atPath: trashedPath))
        let content = try String(contentsOf: target, encoding: .utf8)
        #expect(content == "restore-payload")
    }

    @Test("TrashCleaner.clean keeps trashedPath nil for child when ancestor is also selected")
    func cleanAncestorSelectionLeavesChildTrashedPathNil() throws {
        let rawRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("cachelens-ancestor-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: rawRoot, withIntermediateDirectories: true)
        let root = rawRoot.resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: root) }

        let trash = root.appendingPathComponent(".Trash", isDirectory: true)
        let parentDir = root.appendingPathComponent("CacheDir", isDirectory: true)
        try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
        let child = parentDir.appendingPathComponent("child.bin")
        try Data("abc".utf8).write(to: child)

        let cleaner = TrashCleaner(
            trash: DirectoryTrash(trashDirectory: trash),
            receipts: ReceiptStore(directory: root.appendingPathComponent("receipts")),
            processes: StubProcessChecker(state: .notRunning),
            homeURL: root
        )

        let entries = try cleaner.clean(items: [
            makeSafeItem(path: parentDir.path, bytes: 3),
            makeSafeItem(path: child.path, bytes: 3)
        ])
        #expect(entries.count == 2)
        #expect(entries[0].trashedPath == trash.appendingPathComponent("CacheDir").path)
        #expect(entries[1].trashedPath == nil)
    }

    @Test("ReceiptEntry decodes legacy JSONL lines without trashedPath as nil")
    func receiptEntryBackwardCompatibleDecoding() throws {
        let legacyJSON = """
        {"path":"/tmp/a","toolId":"cursor","type":"disposableCache","risk":"safe","bytes":10,"timestamp":"2026-08-10T00:00:00Z","deletionCostZH":"缓存","deletionCostEN":"cache"}
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(ReceiptEntry.self, from: Data(legacyJSON.utf8))
        #expect(decoded.path == "/tmp/a")
        #expect(decoded.trashedPath == nil)
    }

    @Test("TrashCleaner.restore fails closed on destination exists, missing source, outside trash, and running tool")
    func restoreFailClosedGuards() throws {
        let rawRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("cachelens-restore-guards-\(UUID().uuidString)", isDirectory: true)
        let rawOutside = FileManager.default.temporaryDirectory
            .appendingPathComponent("cachelens-restore-outside-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: rawRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: rawOutside, withIntermediateDirectories: true)
        let root = rawRoot.resolvingSymlinksInPath()
        let outside = rawOutside.resolvingSymlinksInPath()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outside)
        }

        let trash = root.appendingPathComponent(".Trash", isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        let receipts = ReceiptStore(directory: root.appendingPathComponent("receipts"))

        let idleCleaner = TrashCleaner(
            trash: DirectoryTrash(trashDirectory: trash),
            receipts: receipts,
            processes: StubProcessChecker(state: .notRunning),
            homeURL: root
        )

        let dest = root.appendingPathComponent("restored.bin")
        let trashedFile = trash.appendingPathComponent("restored.bin")
        try Data("from-trash".utf8).write(to: trashedFile)

        // 1. Missing trashedPath -> restoreSourceMissing
        let nilPathEntry = ReceiptEntry(
            path: dest.path,
            toolId: "cursor",
            type: .disposableCache,
            risk: .safe,
            bytes: 10,
            timestamp: Date(),
            deletionCostZH: "缓存",
            deletionCostEN: "cache",
            trashedPath: nil
        )
        #expect(throws: CacheLensError.restoreSourceMissing(dest.path)) {
            _ = try idleCleaner.restore(entry: nilPathEntry, allowedTrashRoot: trash)
        }

        // 2. Running process -> processRunning
        let validEntry = ReceiptEntry(
            path: dest.path,
            toolId: "cursor",
            type: .disposableCache,
            risk: .safe,
            bytes: 10,
            timestamp: Date(),
            deletionCostZH: "缓存",
            deletionCostEN: "cache",
            trashedPath: trashedFile.path
        )
        let runningCleaner = TrashCleaner(
            trash: DirectoryTrash(trashDirectory: trash),
            receipts: receipts,
            processes: StubProcessChecker(state: .running),
            homeURL: root
        )
        #expect(throws: CacheLensError.processRunning("cursor", dest.path)) {
            _ = try runningCleaner.restore(entry: validEntry, allowedTrashRoot: trash)
        }
        #expect(FileManager.default.fileExists(atPath: trashedFile.path))

        // 3. Unknown process state -> processStateUnknown
        let unknownCleaner = TrashCleaner(
            trash: DirectoryTrash(trashDirectory: trash),
            receipts: receipts,
            processes: StubProcessChecker(state: .unknown),
            homeURL: root
        )
        #expect(throws: CacheLensError.processStateUnknown("cursor", dest.path)) {
            _ = try unknownCleaner.restore(entry: validEntry, allowedTrashRoot: trash)
        }

        // 4. Outside trash root -> restoreOutsideTrash
        let outsideFile = outside.appendingPathComponent("secret.bin")
        try Data("outside".utf8).write(to: outsideFile)
        let outsideEntry = ReceiptEntry(
            path: dest.path,
            toolId: "cursor",
            type: .disposableCache,
            risk: .safe,
            bytes: 7,
            timestamp: Date(),
            deletionCostZH: "缓存",
            deletionCostEN: "cache",
            trashedPath: outsideFile.path
        )
        #expect(throws: CacheLensError.restoreOutsideTrash(outsideFile.path)) {
            _ = try idleCleaner.restore(entry: outsideEntry, allowedTrashRoot: trash)
        }

        // 4b. Symlink inside trash pointing outside trash -> restoreOutsideTrash
        let symlinkInTrash = trash.appendingPathComponent("evil-link")
        try FileManager.default.createSymbolicLink(at: symlinkInTrash, withDestinationURL: outsideFile)
        let symlinkEntry = ReceiptEntry(
            path: dest.path,
            toolId: "cursor",
            type: .disposableCache,
            risk: .safe,
            bytes: 7,
            timestamp: Date(),
            deletionCostZH: "缓存",
            deletionCostEN: "cache",
            trashedPath: symlinkInTrash.path
        )
        #expect(throws: CacheLensError.restoreOutsideTrash(symlinkInTrash.path)) {
            _ = try idleCleaner.restore(entry: symlinkEntry, allowedTrashRoot: trash)
        }

        // 5. Missing source in trash -> restoreSourceMissing
        let missingTrashed = trash.appendingPathComponent("does-not-exist.bin")
        let missingSourceEntry = ReceiptEntry(
            path: dest.path,
            toolId: "cursor",
            type: .disposableCache,
            risk: .safe,
            bytes: 10,
            timestamp: Date(),
            deletionCostZH: "缓存",
            deletionCostEN: "cache",
            trashedPath: missingTrashed.path
        )
        #expect(throws: CacheLensError.restoreSourceMissing(missingTrashed.path)) {
            _ = try idleCleaner.restore(entry: missingSourceEntry, allowedTrashRoot: trash)
        }

        // 6. Destination already exists -> restoreDestinationExists (never overwrite)
        try Data("new-content".utf8).write(to: dest)
        #expect(throws: CacheLensError.restoreDestinationExists(dest.path)) {
            _ = try idleCleaner.restore(entry: validEntry, allowedTrashRoot: trash)
        }
        #expect(try String(contentsOf: dest, encoding: .utf8) == "new-content")
        #expect(FileManager.default.fileExists(atPath: trashedFile.path))

        // 7. Destination escaping home -> pathOutsideHome
        let escapeDestEntry = ReceiptEntry(
            path: outside.appendingPathComponent("escaped-dest.bin").path,
            toolId: "cursor",
            type: .disposableCache,
            risk: .safe,
            bytes: 10,
            timestamp: Date(),
            deletionCostZH: "缓存",
            deletionCostEN: "cache",
            trashedPath: trashedFile.path
        )
        #expect(throws: CacheLensError.pathOutsideHome(escapeDestEntry.path)) {
            _ = try idleCleaner.restore(entry: escapeDestEntry, allowedTrashRoot: trash)
        }
    }

    @Test("ScanSnapshotStore save/load roundtrip, corrupt handling, and computeDelta accuracy")
    func scanSnapshotStoreRoundtripAndDelta() throws {
        let rawRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("cachelens-snapshot-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: rawRoot, withIntermediateDirectories: true)
        let root = rawRoot.resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: root) }

        let defaultURL = ScanSnapshotStore.defaultURL(home: root)
        #expect(defaultURL.path == root.appendingPathComponent("Library/Application Support/CacheLens/last-scan.json").path)

        let store = ScanSnapshotStore(fileURL: defaultURL)
        #expect(try store.load() == nil)

        // Corrupt JSON returns nil cleanly
        try FileManager.default.createDirectory(at: defaultURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{corrupt json".utf8).write(to: defaultURL)
        #expect(try store.load() == nil)

        let t0 = Date(timeIntervalSince1970: 1_796_100_000)
        let c1 = Classification(
            type: .disposableCache,
            risk: .safe,
            deletionCostZH: "缓存",
            deletionCostEN: "cache",
            recoveryHintZH: "废纸篓",
            recoveryHintEN: "Trash"
        )
        let prevResult = ScanResult(
            buckets: [
                RadarBucket(toolId: "cursor", displayNameZH: "Cursor", displayNameEN: "Cursor", totalBytes: 1000, safeBytes: 1000, reviewBytes: 0, protectBytes: 0, itemCount: 2),
                RadarBucket(toolId: "codex", displayNameZH: "Codex", displayNameEN: "Codex", totalBytes: 500, safeBytes: 0, reviewBytes: 500, protectBytes: 0, itemCount: 1)
            ],
            items: [
                ScanItem(toolId: "cursor", category: "caches", path: "/h/.cursor/a", bytes: 400, classification: c1),
                ScanItem(toolId: "cursor", category: "caches", path: "/h/.cursor/b", bytes: 600, classification: c1),
                ScanItem(toolId: "codex", category: "logs", path: "/h/.codex/log", bytes: 500, classification: c1)
            ]
        )

        try store.save(result: prevResult, now: t0)
        let loaded = try #require(try store.load())
        #expect(loaded.timestamp == t0)
        #expect(loaded.bucketBytes == ["cursor": 1000, "codex": 500])
        #expect(loaded.itemBytes == ["/h/.cursor/a": 400, "/h/.cursor/b": 600, "/h/.codex/log": 500])

        let currResult = ScanResult(
            buckets: [
                RadarBucket(toolId: "cursor", displayNameZH: "Cursor", displayNameEN: "Cursor", totalBytes: 1650, safeBytes: 1650, reviewBytes: 0, protectBytes: 0, itemCount: 3),
                RadarBucket(toolId: "codex", displayNameZH: "Codex", displayNameEN: "Codex", totalBytes: 200, safeBytes: 0, reviewBytes: 200, protectBytes: 0, itemCount: 1),
                RadarBucket(toolId: "zed", displayNameZH: "Zed", displayNameEN: "Zed", totalBytes: 999, safeBytes: 0, reviewBytes: 999, protectBytes: 0, itemCount: 1)
            ],
            items: [
                ScanItem(toolId: "cursor", category: "caches", path: "/h/.cursor/a", bytes: 1150, classification: c1), // +750 growth
                ScanItem(toolId: "cursor", category: "caches", path: "/h/.cursor/b", bytes: 500, classification: c1),  // -100 shrink
                ScanItem(toolId: "zed", category: "logs", path: "/h/.zed/log", bytes: 999, classification: c1)         // new key -> omitted
                // /h/.codex/log absent in current -> -500 shrink
            ]
        )

        let delta = ScanSnapshotStore.computeDelta(previous: loaded, current: currResult)
        #expect(delta.previousTimestamp == t0)
        #expect(delta.bucketDeltas["cursor"] == 650)
        #expect(delta.bucketDeltas["codex"] == -300)
        #expect(delta.bucketDeltas["zed"] == nil)

        #expect(delta.itemDeltas["/h/.cursor/a"] == 750)
        #expect(delta.itemDeltas["/h/.cursor/b"] == -100)
        #expect(delta.itemDeltas["/h/.codex/log"] == -500)
        #expect(delta.itemDeltas["/h/.zed/log"] == nil)
    }

    @Test("SystemProcessChecker rejects argument path false positives and matches genuine executables")
    func processDetectionFalsePositivesAndPositives() {
        let cursorPatterns = SystemProcessChecker.patterns["cursor"]!
        let claudePatterns = SystemProcessChecker.patterns["claude-code"]!

        // Negative cases: argument paths containing tool names must NEVER trigger
        #expect(!SystemProcessChecker.isAnyProcessRunning(patterns: cursorPatterns, in: "grep cursor /tmp/x"))
        #expect(!SystemProcessChecker.isAnyProcessRunning(patterns: cursorPatterns, in: "vim /Users/u/cursor-docs/a.md"))
        #expect(!SystemProcessChecker.isAnyProcessRunning(patterns: cursorPatterns, in: "vim /Applications/Cursor.app/Contents/Info.plist"))
        #expect(!SystemProcessChecker.isAnyProcessRunning(patterns: claudePatterns, in: "/usr/bin/grep /claude /tmp/x"))
        #expect(!SystemProcessChecker.isAnyProcessRunning(patterns: cursorPatterns, in: "python3 /Users/u/cursor-docs/script.py"))

        // Positive cases
        #expect(SystemProcessChecker.isAnyProcessRunning(patterns: cursorPatterns, in: "/Applications/Cursor.app/Contents/MacOS/Cursor"))
        #expect(SystemProcessChecker.isAnyProcessRunning(patterns: cursorPatterns, in: "cursor"))
        #expect(SystemProcessChecker.isAnyProcessRunning(patterns: cursorPatterns, in: "/usr/local/bin/cursor --wait"))
        #expect(SystemProcessChecker.isAnyProcessRunning(patterns: claudePatterns, in: "/usr/local/bin/claude"))
        #expect(SystemProcessChecker.isAnyProcessRunning(patterns: claudePatterns, in: "node /opt/node_modules/@anthropic-ai/claude-code/cli.js"))
        #expect(SystemProcessChecker.isAnyProcessRunning(patterns: SystemProcessChecker.patterns["lmstudio"]!, in: "/Applications/LM Studio.app/Contents/MacOS/LM Studio --no-sandbox"))
        #expect(SystemProcessChecker.isAnyProcessRunning(patterns: SystemProcessChecker.patterns["codex"]!, in: "codex exec \"fix\""))

        // Batch runningToolIds
        let psSample = """
        vim /Users/u/cursor-docs/a.md
        /Applications/Cursor.app/Contents/MacOS/Cursor --enable-features=Foo
        node /opt/node_modules/@anthropic-ai/claude-code/cli.js
        """
        let running = SystemProcessChecker.runningToolIds(
            for: ["cursor", "claude-code", "zed", "aider", "unknown-tool"],
            in: psSample
        )
        #expect(running == Set(["cursor", "claude-code"]))
        #expect(SystemProcessChecker().runningToolIds(for: []).isEmpty)
    }
}
