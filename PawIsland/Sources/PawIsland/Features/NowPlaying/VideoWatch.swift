import AppKit
import IOKit.pwr_mgt

/// Whether a playing app is showing a video. No player says so, but an app with a video on screen asks macOS
/// to keep the display on, and lets go when it is paused or out of sight. Sound alone does not do that.
enum VideoWatch {
    /// Pure: any app that is playing also keeps the display on.
    static func isVideo(playing: [(bundle: String, pid: Int32)], holders: [(bundle: String?, pid: Int32)]) -> Bool {
        playing.contains { player in
            holders.contains { $0.pid == player.pid || ($0.bundle != nil && $0.bundle == player.bundle) }
        }
    }

    static func holders() -> [(bundle: String?, pid: Int32)] {
        var result: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&result) == kIOReturnSuccess,
              let all = result?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return [] }
        let types = [kIOPMAssertPreventUserIdleDisplaySleep, kIOPMAssertionTypeNoDisplaySleep]
        var pids = Set<Int32>()
        for (pid, list) in all {
            for assertion in list where types.contains(assertion["AssertType"] as? String ?? "") {
                // System services may hold it for an app.
                pids.insert((assertion["AssertionOnBehalfOfPID"] as? NSNumber)?.int32Value ?? pid.int32Value)
            }
        }
        return pids.map { (NSRunningApplication(processIdentifier: $0)?.bundleIdentifier, $0) }
    }
}
