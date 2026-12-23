import Foundation

/// Reopens an app once its current process has exited.
///
/// Opening the new copy while the old one is still running makes the Dock add a second icon
/// next to the pinned one, so a detached shell waits for the exit first.
public enum AppRelauncher {
    private static let script = #"""
    trap '' HUP
    remaining=600
    while /bin/kill -0 "$1" 2>/dev/null; do
        [ "$remaining" -gt 0 ] || exit 0
        remaining=$((remaining - 1))
        /bin/sleep 0.1
    done
    exec "$3" "$2"
    """#

    /// The app stays closed if the process is still running after about a minute, as when quitting was cancelled.
    public static func reopenAfterExit(
        of processID: Int32 = ProcessInfo.processInfo.processIdentifier,
        bundleURL: URL,
        opener: URL = URL(fileURLWithPath: "/usr/bin/open")
    ) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script, "token-taken-relaunch", String(processID), bundleURL.path, opener.path]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }
}
