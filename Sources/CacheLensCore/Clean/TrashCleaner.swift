import Foundation

public enum ProcessState: Sendable, Equatable {
    case running
    case notRunning
    case unknown
}

public protocol ProcessChecking: Sendable {
    func state(for toolId: String) -> ProcessState
}

public struct SystemProcessChecker: ProcessChecking {
    // Keep this tied to the small bundled catalog. Match distinctive command fragments only.
    public static let patterns: [String: [String]] = [
        "cursor": ["/cursor.app/", "cursor"],
        "claude-code": ["/claude", "@anthropic-ai/claude-code", "/claude.app/"],
        "codex": ["/codex", "codex exec", "codex-cli", "/codex.app/"],
        "ollama": ["/ollama"],
        "lmstudio": ["/lm studio.app/", "/lmstudio"],
        "huggingface": ["huggingface-cli"],
        // Continue/Cline/Roo Code live inside host editors; refuse while those hosts appear running.
        "continue": ["/cursor.app/", "/visual studio code.app/", "/code - insiders.app/", "/code.app/", "/windsurf.app/", "/trae.app/"],
        "cline": ["/cursor.app/", "/visual studio code.app/", "/code - insiders.app/", "/code.app/", "/windsurf.app/", "/trae.app/", "cline"],
        "xcode": ["/xcode.app/", "/xcodebuild"],
        "antigravity": ["/antigravity.app/", "antigravity"],
        "windsurf": ["/windsurf.app/", "windsurf", "codeium-language-server"],
        "trae": ["/trae.app/", "trae"],
        "roo-code": ["/cursor.app/", "/visual studio code.app/", "/code - insiders.app/", "/code.app/", "/windsurf.app/", "/trae.app/", "roo-cline"],
        "opencode": ["ai.opencode.desktop", "opencode"],
        "zed": ["/zed.app/", "zed"],
        "aider": ["/aider", "aider"]
    ]

    public init() {}

    public func state(for toolId: String) -> ProcessState {
        guard let patterns = Self.patterns[toolId] else { return .unknown }
        guard let commands = Self.fetchRunningCommands() else { return .unknown }
        return Self.isAnyProcessRunning(patterns: patterns, in: commands) ? .running : .notRunning
    }

    /// Probes all requested tools in a single `/bin/ps` invocation for lightweight UI badges.
    /// Returns an empty set if `/bin/ps` fails (whereas `state(for:)` remains fail-closed `.unknown`).
    public func runningToolIds(for toolIds: [String]) -> Set<String> {
        guard !toolIds.isEmpty, let commands = Self.fetchRunningCommands() else {
            return []
        }
        return Self.runningToolIds(for: toolIds, in: commands)
    }

    public static func runningToolIds(for toolIds: [String], in commands: String) -> Set<String> {
        var running = Set<String>()
        for toolId in toolIds {
            guard let patterns = Self.patterns[toolId] else { continue }
            if isAnyProcessRunning(patterns: patterns, in: commands) {
                running.insert(toolId)
            }
        }
        return running
    }

    private static func fetchRunningCommands() -> String? {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-axo", "command="]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            return String(decoding: data, as: UTF8.self)
        } catch {
            return nil
        }
    }

    public static func isAnyProcessRunning(patterns: [String], in commands: String) -> Bool {
        let parsedLines = commands
            .split(whereSeparator: \.isNewline)
            .compactMap { parseProcessLine(String($0)) }
        for pattern in patterns {
            let lowerPattern = pattern.lowercased()
            for line in parsedLines {
                if matches(lowerPattern: lowerPattern, line: line) {
                    return true
                }
            }
        }
        return false
    }

    private struct ParsedProcessLine {
        let execPortion: String
        let execBasename: String
        let appBinaryBasename: String?
        let remainder: String
    }

    private static func parseProcessLine(_ rawLine: String) -> ParsedProcessLine? {
        let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lowerLine = trimmed.lowercased()

        // macOS .app bundles frequently contain spaces (e.g. "LM Studio.app", "Visual Studio Code.app").
        // Only treat `.app/` as the running bundle executable when it appears at the start of argv0,
        // before any separate path argument (` /`) or option flag (` -`).
        if lowerLine.hasPrefix("/"), let appRange = lowerLine.range(of: ".app/") {
            let beforeApp = lowerLine[..<appRange.lowerBound]
            if !beforeApp.contains(" /") && !beforeApp.contains(" -") {
                let afterApp = lowerLine[appRange.upperBound...]
                let flagIndex = afterApp.range(of: " -")?.lowerBound
                let pathArgIndex = afterApp.range(of: " /")?.lowerBound
                let stopIndex: String.Index
                switch (flagIndex, pathArgIndex) {
                case let (a?, b?): stopIndex = min(a, b)
                case let (a?, nil): stopIndex = a
                case let (nil, b?): stopIndex = b
                case (nil, nil): stopIndex = lowerLine.endIndex
                }
                let execPortion = String(lowerLine[..<stopIndex]).trimmingCharacters(in: .whitespaces)
                let remainder = String(lowerLine[stopIndex...]).trimmingCharacters(in: .whitespaces)
                let execBasename = basename(of: execPortion)
                var appBinaryBasename: String? = nil
                if let macOSRange = execPortion.range(of: "/contents/macos/", options: .backwards) {
                    let tail = execPortion[macOSRange.upperBound...]
                    if let firstToken = tail.split(whereSeparator: \.isWhitespace).first {
                        appBinaryBasename = String(firstToken)
                    }
                }
                return ParsedProcessLine(
                    execPortion: execPortion,
                    execBasename: execBasename,
                    appBinaryBasename: appBinaryBasename,
                    remainder: remainder
                )
            }
        }

        let execPortion: String
        let remainder: String
        if let spaceIdx = lowerLine.firstIndex(where: \.isWhitespace) {
            execPortion = String(lowerLine[..<spaceIdx])
            remainder = String(lowerLine[spaceIdx...]).trimmingCharacters(in: .whitespaces)
        } else {
            execPortion = lowerLine
            remainder = ""
        }
        return ParsedProcessLine(
            execPortion: execPortion,
            execBasename: basename(of: execPortion),
            appBinaryBasename: nil,
            remainder: remainder
        )
    }

    private static func basename(of path: String) -> String {
        if let slash = path.lastIndex(of: "/") {
            return String(path[path.index(after: slash)...])
        }
        return path
    }

    private static func isKnownRunner(_ basename: String) -> Bool {
        if ["node", "nodejs", "bun", "deno", "npx", "tsx", "python", "python3", "uv", "uvx", "pipx"].contains(basename) {
            return true
        }
        if basename.hasPrefix("python3.") {
            return true
        }
        if basename.hasPrefix("node"), basename.count > 4, basename.dropFirst(4).allSatisfy(\.isNumber) {
            return true
        }
        return false
    }

    private static func firstScriptToken(in remainder: String) -> String? {
        let tokens = remainder.split(whereSeparator: \.isWhitespace).map(String.init)
        for token in tokens {
            if token == "-m" || token == "-c" || token == "-e" {
                return nil
            }
            if !token.hasPrefix("-") {
                return token
            }
        }
        return nil
    }

    private static func stripKnownScriptExtension(_ name: String) -> String {
        for ext in [".js", ".mjs", ".cjs", ".ts", ".py"] {
            if name.hasSuffix(ext) {
                return String(name.dropLast(ext.count))
            }
        }
        return name
    }

    private static func matches(lowerPattern: String, line: ParsedProcessLine) -> Bool {
        if lowerPattern.contains("/") {
            if lowerPattern.hasPrefix("/") {
                if line.execPortion.contains(lowerPattern) {
                    return true
                }
                if isKnownRunner(line.execBasename), let script = firstScriptToken(in: line.remainder) {
                    return script.hasSuffix(lowerPattern)
                        || script.contains(lowerPattern + "/")
                        || script.contains(lowerPattern + ".")
                }
                return false
            } else {
                // Scoped package / sub-path fragment (e.g. "@anthropic-ai/claude-code")
                if line.execPortion.contains(lowerPattern) {
                    return true
                }
                if isKnownRunner(line.execBasename), let script = firstScriptToken(in: line.remainder) {
                    return script.contains(lowerPattern)
                }
                return false
            }
        }

        // Subcommand pattern (e.g. "codex exec")
        if lowerPattern.contains(" ") {
            let parts = lowerPattern.split(whereSeparator: \.isWhitespace).map(String.init)
            guard parts.count == 2 else { return false }
            let cmd = parts[0]
            let subcmd = parts[1]
            let remTokens = line.remainder.split(whereSeparator: \.isWhitespace).map(String.init)
            if line.execBasename == cmd || line.appBinaryBasename == cmd {
                return remTokens.first == subcmd
            }
            if isKnownRunner(line.execBasename), let scriptIdx = remTokens.firstIndex(where: { !$0.hasPrefix("-") }) {
                let scriptName = stripKnownScriptExtension(basename(of: remTokens[scriptIdx]))
                if scriptName == cmd, scriptIdx + 1 < remTokens.count {
                    return remTokens[scriptIdx + 1] == subcmd
                }
            }
            return false
        }

        // Bare-word pattern: match executable basename or explicit CLI runner invocation only.
        if line.execBasename == lowerPattern || line.appBinaryBasename == lowerPattern {
            return true
        }
        if (lowerPattern.contains(".") || lowerPattern == "codeium-language-server"),
           line.execPortion.contains(lowerPattern) {
            return true
        }
        if isKnownRunner(line.execBasename) {
            let remTokens = line.remainder.split(whereSeparator: \.isWhitespace).map(String.init)
            for idx in remTokens.indices where remTokens[idx] == "-m" {
                if idx + 1 < remTokens.count {
                    let mod = remTokens[idx + 1]
                    if mod == lowerPattern || mod.hasPrefix(lowerPattern + ".") {
                        return true
                    }
                }
            }
            if let script = firstScriptToken(in: line.remainder) {
                let scriptName = stripKnownScriptExtension(basename(of: script))
                if scriptName == lowerPattern {
                    return true
                }
                if script.contains("/node_modules/")
                    && (script.contains("/" + lowerPattern + "/") || script.hasSuffix("/" + lowerPattern)) {
                    return true
                }
            }
        }
        return false
    }
}

public protocol TrashPerforming: Sendable {
    @discardableResult
    func trashItem(at url: URL) throws -> URL?
}

public struct FileManagerTrash: TrashPerforming {
    public init() {}

    @discardableResult
    public func trashItem(at url: URL) throws -> URL? {
        var resulting: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &resulting)
        return resulting as URL?
    }
}

/// Test double that moves items into a local trash directory instead of Finder Trash.
public struct DirectoryTrash: TrashPerforming {
    public var trashDirectory: URL
    nonisolated(unsafe) public var fileManager: FileManager

    public init(trashDirectory: URL, fileManager: FileManager = .default) {
        self.trashDirectory = trashDirectory
        self.fileManager = fileManager
    }

    @discardableResult
    public func trashItem(at url: URL) throws -> URL? {
        try fileManager.createDirectory(at: trashDirectory, withIntermediateDirectories: true)
        let dest = trashDirectory.appendingPathComponent(url.lastPathComponent)
        if fileManager.fileExists(atPath: dest.path) {
            try fileManager.removeItem(at: dest)
        }
        try fileManager.moveItem(at: url, to: dest)
        return dest
    }
}

public struct TrashCleaner: Sendable {
    public var trash: any TrashPerforming
    public var receipts: ReceiptStore
    public var processes: any ProcessChecking
    public var homeURL: URL
    nonisolated(unsafe) public var fileManager: FileManager

    public init(
        trash: any TrashPerforming = FileManagerTrash(),
        receipts: ReceiptStore,
        processes: any ProcessChecking = SystemProcessChecker(),
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default
    ) {
        self.trash = trash
        self.receipts = receipts
        self.processes = processes
        self.homeURL = homeURL
        self.fileManager = fileManager
    }

    public func validate(items: [ScanItem]) throws {
        try receipts.preflightCheck()
        var checkedToolStates: [String: ProcessState] = [:]
        for item in items {
            guard item.classification.isSelectable else {
                throw CacheLensError.protectNotSelectable(item.path)
            }
            try ensureInsideHome(item.path)
            let state: ProcessState
            if let cached = checkedToolStates[item.toolId] {
                state = cached
            } else {
                state = processes.state(for: item.toolId)
                checkedToolStates[item.toolId] = state
            }
            switch state {
            case .running:
                throw CacheLensError.processRunning(item.toolId, item.path)
            case .unknown:
                throw CacheLensError.processStateUnknown(item.toolId, item.path)
            case .notRunning:
                break
            }
        }
    }

    @discardableResult
    public func clean(items: [ScanItem], now: Date = Date()) throws -> [ReceiptEntry] {
        try validate(items: items)
        var written: [ReceiptEntry] = []
        let selectedPaths = Set(items.map { URL(fileURLWithPath: $0.path).standardizedFileURL.path })
        for item in items {
            let itemStd = URL(fileURLWithPath: item.path).standardizedFileURL.path
            let hasAncestorInSelection = selectedPaths.contains { parent in
                parent != itemStd && itemStd.hasPrefix(parent + "/")
            }
            var entry = ReceiptEntry(
                path: item.path,
                toolId: item.toolId,
                type: item.classification.type,
                risk: item.classification.risk,
                bytes: item.bytes,
                timestamp: now,
                deletionCostZH: item.classification.deletionCostZH,
                deletionCostEN: item.classification.deletionCostEN,
                trashedPath: nil
            )
            if hasAncestorInSelection {
                // Ancestor directory was also selected and trashed, which trashes this item too.
                // Record the receipt without attempting to move a path that no longer exists.
                do {
                    try receipts.append(entry)
                } catch {
                    fputs("CacheLens warning: Failed to record receipt for \(item.path): \(error.localizedDescription)\n", stderr)
                }
                written.append(entry)
                continue
            }
            let url = URL(fileURLWithPath: item.path)
            guard fileManager.fileExists(atPath: url.path) else {
                throw CacheLensError.pathNotFound(item.path)
            }
            // Re-check after existence: broken symlinks resolve differently once present.
            try ensureInsideHome(item.path)
            let trashedURL: URL?
            do {
                trashedURL = try trash.trashItem(at: url)
            } catch {
                throw CacheLensError.trashFailed(item.path)
            }
            entry.trashedPath = trashedURL?.path
            do {
                try receipts.append(entry)
            } catch {
                fputs("CacheLens warning: Failed to record receipt for \(item.path): \(error.localizedDescription)\n", stderr)
            }
            written.append(entry)
        }
        return written
    }

    @discardableResult
    public func restore(entry: ReceiptEntry, allowedTrashRoot: URL? = nil) throws -> URL {
        guard let rawTrashedPath = entry.trashedPath, !rawTrashedPath.isEmpty else {
            throw CacheLensError.restoreSourceMissing(entry.path)
        }

        switch processes.state(for: entry.toolId) {
        case .running:
            throw CacheLensError.processRunning(entry.toolId, entry.path)
        case .unknown:
            throw CacheLensError.processStateUnknown(entry.toolId, entry.path)
        case .notRunning:
            break
        }

        let trashRoot = (allowedTrashRoot ?? homeURL.appendingPathComponent(".Trash", isDirectory: true))
            .standardizedFileURL
            .resolvingSymlinksInPath()
        let trashedURL = URL(fileURLWithPath: rawTrashedPath)
            .standardizedFileURL
            .resolvingSymlinksInPath()
        let trashRootPath = trashRoot.path
        let trashPrefix = trashRootPath == "/" ? "/" : trashRootPath + "/"
        guard trashedURL.path != trashRootPath && trashedURL.path.hasPrefix(trashPrefix) else {
            throw CacheLensError.restoreOutsideTrash(rawTrashedPath)
        }

        guard fileManager.fileExists(atPath: trashedURL.path) else {
            throw CacheLensError.restoreSourceMissing(trashedURL.path)
        }

        try ensureDestinationInsideHome(entry.path)

        let destURL = URL(fileURLWithPath: entry.path).standardizedFileURL
        if fileManager.fileExists(atPath: destURL.path)
            || (try? fileManager.attributesOfItem(atPath: destURL.path)) != nil {
            throw CacheLensError.restoreDestinationExists(entry.path)
        }

        do {
            try fileManager.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fileManager.moveItem(at: trashedURL, to: destURL)
            return destURL
        } catch {
            throw CacheLensError.restoreFailed(entry.path)
        }
    }

    /// Fail closed: resolved target (symlink / ..) must stay under configured home.
    private func ensureInsideHome(_ path: String) throws {
        let resolved = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
        let home = homeURL.standardizedFileURL.resolvingSymlinksInPath()
        let resolvedPath = resolved.path
        let homePath = home.path
        guard resolvedPath == homePath || resolvedPath.hasPrefix(homePath + "/") else {
            throw CacheLensError.pathOutsideHome(path)
        }
    }

    /// Fail closed for restore destinations whose parent directories may not exist yet.
    private func ensureDestinationInsideHome(_ path: String) throws {
        let home = homeURL.standardizedFileURL.resolvingSymlinksInPath()
        let homePath = home.path
        let destResolved = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
        guard destResolved.path != homePath && destResolved.path.hasPrefix(homePath + "/") else {
            throw CacheLensError.pathOutsideHome(path)
        }
        let parentURL = URL(fileURLWithPath: path).standardizedFileURL.deletingLastPathComponent()
        try ensureInsideHome(parentURL.path)

        // Walk up to the deepest existing ancestor to ensure no intermediate symlink escapes home.
        var cursor = parentURL
        while cursor.path != "/" && !fileManager.fileExists(atPath: cursor.path) {
            cursor = cursor.deletingLastPathComponent()
        }
        let cursorResolved = cursor.standardizedFileURL.resolvingSymlinksInPath()
        guard cursorResolved.path == homePath || cursorResolved.path.hasPrefix(homePath + "/") else {
            throw CacheLensError.pathOutsideHome(path)
        }
    }
}

public struct ReceiptStore: Sendable {
    public var directory: URL
    nonisolated(unsafe) public var fileManager: FileManager

    public init(directory: URL, fileManager: FileManager = .default) {
        self.directory = directory
        self.fileManager = fileManager
    }

    public static func defaultDirectory(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home
            .appendingPathComponent("Library/Application Support/CacheLens/receipts", isDirectory: true)
    }

    private var fileURL: URL {
        directory.appendingPathComponent("receipts.jsonl")
    }

    public func preflightCheck() throws {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        if fileManager.fileExists(atPath: fileURL.path) {
            let handle = try FileHandle(forWritingTo: fileURL)
            try handle.close()
        } else {
            let probe = directory.appendingPathComponent(".probe_\(UUID().uuidString)")
            try Data().write(to: probe)
            try? fileManager.removeItem(at: probe)
        }
    }

    public func append(_ entry: ReceiptEntry) throws {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var data = try encoder.encode(entry)
        data.append(contentsOf: "\n".utf8)
        if fileManager.fileExists(atPath: fileURL.path) {
            let handle = try FileHandle(forWritingTo: fileURL)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
        } else {
            try data.write(to: fileURL)
        }
    }

    public func loadAll() throws -> [ReceiptEntry] {
        guard fileManager.fileExists(atPath: fileURL.path) else { return [] }
        let text = try String(contentsOf: fileURL, encoding: .utf8)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try text
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { line in
                try decoder.decode(ReceiptEntry.self, from: Data(line.utf8))
            }
    }
}

public enum ByteFormat {
    public static func string(_ bytes: UInt64) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var value = Double(bytes)
        var idx = 0
        while value >= 1024, idx < units.count - 1 {
            value /= 1024
            idx += 1
        }
        if idx == 0 {
            return "\(bytes) B"
        }
        return String(format: "%.1f %@", value, units[idx])
    }
}
