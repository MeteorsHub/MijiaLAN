import Foundation

/// Typed Matter protocol events as JSON lines. Devices appear only as local numbers, never as names, IDs or addresses.
public final class MatterJournal: @unchecked Sendable {
    public struct Event: Codable, Equatable, Sendable {
        public var at: Date
        public var operation: UUID?
        public var matter: MatterDiagnosticsRecord
    }

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "MijiaLAN.matter-journal", qos: .utility)
    private let file: URL?
    private let byteLimit: Int
    private var aliases: [String: Int] = [:]
    private var events: [Event] = []
    private static let memoryLimit = 500

    /// `file: nil` keeps events in memory only.
    public init(file: URL?, byteLimit: Int = 8 * 1024 * 1024) {
        self.file = file
        self.byteLimit = byteLimit
    }

    public static var standardFile: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return support.appendingPathComponent("MijiaLAN/Diagnostics/matter-events.jsonl")
    }

    public func alias(for identifier: String) -> Int {
        lock.withLock {
            if let known = aliases[identifier] { return known }
            let next = aliases.count + 1
            aliases[identifier] = next
            return next
        }
    }

    public func record(_ input: MatterDiagnosticsRecord, operation: UUID? = nil) {
        guard let record = input.validated() else { return }
        let event = Event(at: Date(), operation: operation, matter: record)
        lock.withLock {
            events.append(event)
            if events.count > Self.memoryLimit { events.removeFirst(events.count - Self.memoryLimit) }
        }
        guard file != nil else { return }
        queue.async { self.write(event) }
    }

    public func snapshot() -> [Event] { lock.withLock { events } }
    /// Waits for submitted events to reach the file.
    public func flush() { queue.sync {} }

    static func encode(_ event: Event) -> Data? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(event)).map { $0 + [0x0a] }
    }

    private func write(_ event: Event) {
        guard let file, let line = Self.encode(event) else { return }
        let files = FileManager.default
        try? files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let size = (try? files.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
        if size + line.count > byteLimit {
            let previous = file.appendingPathExtension("1")
            try? files.removeItem(at: previous)
            try? files.moveItem(at: file, to: previous)
        }
        if !files.fileExists(atPath: file.path) {
            files.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        guard let handle = try? FileHandle(forWritingTo: file) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: line)
    }
}
