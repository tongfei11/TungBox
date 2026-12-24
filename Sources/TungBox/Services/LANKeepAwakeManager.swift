import Foundation
import IOKit.pwr_mgt

/// Holds an IOKit power assertion to prevent macOS idle sleep while LAN Gateway is active.
@MainActor
final class LANKeepAwakeManager {
    private var assertionID: IOPMAssertionID = 0
    private(set) var isActive: Bool = false

    func setEnabled(_ enabled: Bool) {
        if enabled {
            acquireIfNeeded()
        } else {
            releaseIfNeeded()
        }
    }

    private func acquireIfNeeded() {
        guard !isActive else { return }
        var id: IOPMAssertionID = 0
        let reason = "TungBox LAN Gateway active" as CFString
        let status = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason,
            &id
        )
        if status == kIOReturnSuccess {
            assertionID = id
            isActive = true
        }
    }

    private func releaseIfNeeded() {
        guard isActive else { return }
        IOPMAssertionRelease(assertionID)
        assertionID = 0
        isActive = false
    }

    deinit {
        if isActive {
            IOPMAssertionRelease(assertionID)
        }
    }
}
