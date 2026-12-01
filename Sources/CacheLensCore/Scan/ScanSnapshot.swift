import Foundation

/// Persisted byte-footprint snapshot from a local scan, used to compute growth/shrink deltas.
/// Stored locally only; never transmitted.
public struct ScanSnapshot: Codable, Sendable, Equatable {
    public var timestamp: Date
    public var bucketBytes: [String: UInt64]
    public var itemBytes: [String: UInt64]

    public init(
        timestamp: Date,
        bucketBytes: [String: UInt64],
        itemBytes: [String: UInt64]
    ) {
        self.timestamp = timestamp
        self.bucketBytes = bucketBytes
        self.itemBytes = itemBytes
    }
}

/// Signed byte-change deltas between a previous `ScanSnapshot` and a current `ScanResult`.
/// Keys absent from `previous` are omitted so newly discovered paths are not reported as synthetic growth.
public struct ScanDelta: Sendable, Equatable {
    public var previousTimestamp: Date
    public var bucketDeltas: [String: Int64]
    public var itemDeltas: [String: Int64]

    public init(
        previousTimestamp: Date,
        bucketDeltas: [String: Int64],
        itemDeltas: [String: Int64]
    ) {
        self.previousTimestamp = previousTimestamp
        self.bucketDeltas = bucketDeltas
        self.itemDeltas = itemDeltas
    }
}

/// Pure local JSON store for the most recent `ScanSnapshot`.
public struct ScanSnapshotStore: Sendable {
    public var fileURL: URL
    nonisolated(unsafe) public var fileManager: FileManager

    public init(fileURL: URL, fileManager: FileManager = .default) {
        self.fileURL = fileURL
        self.fileManager = fileManager
    }

    public static func defaultURL(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home
            .appendingPathComponent("Library/Application Support/CacheLens", isDirectory: true)
            .appendingPathComponent("last-scan.json")
    }

    public func load() throws -> ScanSnapshot? {
        guard fileManager.fileExists(atPath: fileURL.path) else {
            return nil
        }
        let data = try Data(contentsOf: fileURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(ScanSnapshot.self, from: data)
    }

    public func save(result: ScanResult, now: Date = Date()) throws {
        try fileManager.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        var bucketBytes: [String: UInt64] = [:]
        for bucket in result.buckets {
            bucketBytes[bucket.toolId, default: 0] &+= bucket.totalBytes
        }
        var itemBytes: [String: UInt64] = [:]
        for item in result.items {
            itemBytes[item.path] = item.bytes
        }
        let snapshot = ScanSnapshot(
            timestamp: now,
            bucketBytes: bucketBytes,
            itemBytes: itemBytes
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(snapshot)
        try data.write(to: fileURL, options: .atomic)
    }

    public static func computeDelta(previous: ScanSnapshot, current: ScanResult) -> ScanDelta {
        var currentBuckets: [String: UInt64] = [:]
        for bucket in current.buckets {
            currentBuckets[bucket.toolId, default: 0] &+= bucket.totalBytes
        }
        var currentItems: [String: UInt64] = [:]
        for item in current.items {
            currentItems[item.path] = item.bytes
        }

        var bucketDeltas: [String: Int64] = [:]
        for (toolId, prevBytes) in previous.bucketBytes {
            let currBytes = currentBuckets[toolId] ?? 0
            bucketDeltas[toolId] = signedDelta(current: currBytes, previous: prevBytes)
        }

        var itemDeltas: [String: Int64] = [:]
        for (path, prevBytes) in previous.itemBytes {
            let currBytes = currentItems[path] ?? 0
            itemDeltas[path] = signedDelta(current: currBytes, previous: prevBytes)
        }

        return ScanDelta(
            previousTimestamp: previous.timestamp,
            bucketDeltas: bucketDeltas,
            itemDeltas: itemDeltas
        )
    }

    private static func signedDelta(current: UInt64, previous: UInt64) -> Int64 {
        if current >= previous {
            let diff = current - previous
            return diff <= UInt64(Int64.max) ? Int64(diff) : Int64.max
        } else {
            let diff = previous - current
            return diff <= UInt64(Int64.max) ? -Int64(diff) : Int64.min
        }
    }
}
