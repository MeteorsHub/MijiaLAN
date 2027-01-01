import Foundation
import MijiaCore
import MijiaLAN
import MijiaSupport
import Testing
@testable import MijiaExtensions

@MainActor
struct MatterPlatformTests {
    @Test("Saved physical-device selection excludes and restores all grouped functions without any device query")
    func groupedSelection() async throws {
        let suite = "matter-group-selection-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "homekit_bridge_enabled")
        let config = LocalHomeConfig(devices: [LocalDevice(did: "1", name: "Purifier", model: "zhimi.airpurifier.rma1",
            host: "192.0.2.1", token: String(repeating: "0", count: 32))])
        let network = MatterSelectionNoNetwork()
        let api = LANMiotAPI(config: { config }, transport: network, specs: TestSpecs.archive)
        let catalog = DeviceController(api: api, config: { config })
        let bridge = MatterBridgeController(defaults: defaults, ephemeral: true)
        bridge.attach(catalog)
        let expected = bridge.selected.map(\.did)
        #expect(Set(expected) == ["1", "1:temperature", "1:humidity"])
        #expect(bridge.selected.allSatisfy { $0.sourceID == "1" && $0.sourceName == "Purifier" })
        bridge.include("1", false)
        #expect(bridge.selected.isEmpty)
        let restored = MatterBridgeController(defaults: defaults, ephemeral: true)
        restored.attach(catalog)
        #expect(restored.selected.isEmpty)
        restored.include("1", true)
        #expect(restored.selected.map(\.did) == expected)
        #expect(defaults.bool(forKey: "homekit_bridge_enabled"))
        #expect(await network.calls == 0)
        bridge.shutdown(); restored.shutdown(); catalog.shutdown(); await api.shutdown()
    }
    @Test("Matter enabled and device selection persist without altering HomeKit settings")
    func independentPlatforms() throws {
        let suite = "matter-test-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "homekit_bridge_enabled")
        let matter = MatterBridgeController(defaults: defaults)
        #expect(!matter.isEnabled)
        matter.isEnabled = true
        matter.include("123", false)
        #expect(defaults.bool(forKey: "homekit_bridge_enabled"))
        let restored = MatterBridgeController(defaults: defaults)
        #expect(restored.isEnabled)
        #expect(!restored.includes("123"))
        matter.isEnabled = false
        #expect(defaults.bool(forKey: "homekit_bridge_enabled"))
        matter.shutdown(); restored.shutdown()
    }
}

private actor MatterSelectionNoNetwork: MiioTransport {
    private(set) var calls = 0
    func exchange(_ packet: Data, host: String, port: UInt16, timeout: TimeSpan) async throws -> Data { calls += 1; throw MiioError.timeout }
    func broadcast(_ packet: Data, port: UInt16, duration: TimeSpan, rounds: Int) async throws -> [MiioDatagram] { calls += 1; return [] }
}

@MainActor
struct MatterStorageSecurityTests {
    @Test("Ephemeral Matter storage is unique and never reuses the production pairing directory")
    func isolation() {
        let first = MatterBridgeController(ephemeral: true)
        let second = MatterBridgeController(ephemeral: true)
        let production = MatterBridgeController()
        #expect(first.storageDirectory != second.storageDirectory)
        #expect(first.storageDirectory != production.storageDirectory)
        #expect(first.storageDirectory.path.hasPrefix(FileManager.default.temporaryDirectory.path))
        #expect(!FileManager.default.fileExists(atPath: first.storageDirectory.path))
        first.shutdown(); second.shutdown(); production.shutdown()
    }
}

@MainActor
struct MatterJournalIntegrationTests {
    @Test("Supervised sidecar diagnostics enter the existing journal with local aliases, while raw stderr remains excluded")
    func structuredChild() async throws {
        let suite = "matter-journal-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let config = LocalHomeConfig(devices: [LocalDevice(did: "private-fixture", name: "Private name", model: "zhimi.airpurifier.rma1", host: "192.0.2.1", token: String(repeating: "0", count: 32))])
        let journal = MatterJournal(file: nil)
        let network = MatterSelectionNoNetwork()
        let api = LANMiotAPI(config: { config }, transport: network, specs: TestSpecs.archive)
        let catalog = DeviceController(api: api, config: { config })
        let bridge = MatterBridgeController(defaults: defaults, ephemeral: true, journal: journal, makeProcess: { _ in
            let child = Process()
            child.executableURL = URL(fileURLWithPath: "/bin/sh")
            child.arguments = ["-c", #"printf '%s\n' '{"event":"diagnostic","diagnostic":{"event":"reportSent","device":1,"endpoint":2,"cluster":258,"attribute":14,"value":8100,"token":"private-secret"}}' '{"event":"ready","paired":true}'; printf '%s\n' 'raw-private-stderr' >&2; while IFS= read -r line; do :; done"#]
            return child
        })
        bridge.attach(catalog)
        bridge.isEnabled = true; bridge.reconcile()
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !journal.snapshot().contains(where: { $0.matter.event == .reportSent }) && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(journal.snapshot().contains { $0.matter.device == 1 && $0.matter.value == 8100 })
        #expect(bridge.selected.allSatisfy { $0.logAlias == 1 })
        let exported = String(decoding: journal.snapshot().compactMap(MatterJournal.encode).reduce(Data(), +), as: UTF8.self)
        for secret in ["private-fixture", "Private name", "192.0.2.1", "private-secret", "raw-private-stderr"] { #expect(!exported.contains(secret)) }
        #expect(await network.calls == 0)
        bridge.shutdown(); catalog.shutdown(); await api.shutdown()
    }
}
