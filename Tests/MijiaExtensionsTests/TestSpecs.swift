import Foundation
@testable import MijiaLAN

/// A temporary specification archive. `DeviceSpecArchive.standard` is the installed app's own storage.
enum TestSpecs {
    static let archive: DeviceSpecArchive = {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MijiaExtensionsTests-specs-" + UUID().uuidString)
        return DeviceSpecArchive(directory: root.appendingPathComponent("specs"), cacheDirectory: root)
    }()
    static var cacheDirectory: URL { archive.cacheDirectory }
}
