import Foundation
import Testing
@testable import MijiaExtensions

struct MatterJournalTests {
    @Test("The journal writes typed, anonymous lines with private permissions and rotates at its limit")
    func fileBoundary() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("matter-journal-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("Diagnostics/events.jsonl")
        let journal = MatterJournal(file: file, byteLimit: 2048)
        var record = MatterDiagnosticsRecord(event: .reportSent)
        record.device = journal.alias(for: "private-device")
        #expect(record.device == 1 && journal.alias(for: "private-device") == 1 && journal.alias(for: "other") == 2)
        for sequence in 0..<60 { record.sequence = sequence; journal.record(record) }
        record.signature = "not-a-digest"; journal.record(record)
        journal.flush()
        #expect(journal.snapshot().count == 60)
        let previous = file.appendingPathExtension("1")
        for url in [file, previous] {
            let data = try Data(contentsOf: url)
            #expect(data.count <= 2048 && !data.isEmpty)
            #expect(!String(decoding: data, as: UTF8.self).contains("private-device"))
            #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int == 0o600)
        }
    }
}
