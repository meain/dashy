import DashyCore
import Foundation
import IOKit.pwr_mgt
import Observation

/// Holds a "no idle sleep" power assertion while any agent is working or has background tasks running, if the setting is on.
/// It stops the Mac sleeping from inactivity; closing the lid still sleeps it. Unless turned off, it also holds the display on,
/// which stops display sleep and the screensaver.
@MainActor
@Observable
final class AwakeKeeper {
    @ObservationIgnored private let store: AgentStore
    @ObservationIgnored private var assertion = IOPMAssertionID(0)
    @ObservationIgnored private var displayAssertion = IOPMAssertionID(0)
    /// The idle-sleep assertion is held right now. The header's "awake" pill shows exactly this.
    private(set) var isHolding = false
    private(set) var isHoldingDisplay = false
    @ObservationIgnored private var timer: Timer?

    init(store: AgentStore) { self.store = store }

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
        update()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        release()
        releaseDisplay()
    }

    func update() {
        let working = store.agents.contains { $0.isWorking || !$0.backgroundTasks.isEmpty || !$0.runningSubagents.isEmpty }
        let want = store.settings.keepAwakeWhileWorking == true && working
        if want { acquire() } else { release() }
        // The display assertion also keeps the screensaver from starting; it follows its own setting.
        if want && store.settings.keepScreenOnWhileWorking != false { acquireDisplay() } else { releaseDisplay() }
    }

    private func acquire() {
        guard !isHolding else { return }
        let rc = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                             IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                             "Dashy agents are working" as CFString, &assertion)
        isHolding = rc == kIOReturnSuccess
    }

    private func release() {
        guard isHolding else { return }
        IOPMAssertionRelease(assertion)
        isHolding = false
    }

    private func acquireDisplay() {
        guard !isHoldingDisplay else { return }
        let rc = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                                             IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                             "Dashy agents are working (screen on)" as CFString, &displayAssertion)
        isHoldingDisplay = rc == kIOReturnSuccess
    }

    private func releaseDisplay() {
        guard isHoldingDisplay else { return }
        IOPMAssertionRelease(displayAssertion)
        isHoldingDisplay = false
    }
}
