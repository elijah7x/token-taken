import Foundation
import XCTest
@testable import TokenTakenKit

final class AppRelauncherTests: XCTestCase {
    func testOpensTheAppOnlyAfterTheOldProcessHasExited() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppRelauncherTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        // Stands in for `open`: records the path it was asked to open.
        let marker = directory.appendingPathComponent("opened")
        let opener = directory.appendingPathComponent("opener.sh")
        try "#!/bin/sh\nprintf '%s' \"$1\" > '\(marker.path).tmp' && /bin/mv '\(marker.path).tmp' '\(marker.path)'\n"
            .write(to: opener, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: opener.path)

        let oldApp = Process()
        oldApp.executableURL = URL(fileURLWithPath: "/bin/sleep")
        oldApp.arguments = ["30"]
        try oldApp.run()
        defer { if oldApp.isRunning { oldApp.terminate() } }

        let bundle = directory.appendingPathComponent("Old App's Copy.app", isDirectory: true)
        try AppRelauncher.reopenAfterExit(of: oldApp.processIdentifier, bundleURL: bundle, opener: opener)

        try await Task.sleep(for: .milliseconds(600))
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))

        oldApp.terminate()
        let deadline = Date.now.addingTimeInterval(10)
        while !FileManager.default.fileExists(atPath: marker.path), Date.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(try String(contentsOf: marker, encoding: .utf8), bundle.path)
    }
}
