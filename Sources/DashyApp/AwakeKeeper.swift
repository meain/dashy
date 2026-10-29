import DashyCore
import Foundation
import IOKit.pwr_mgt
import Observation

/// Holds a "no idle sleep" power assertion while any agent is working or has background tasks running, if the setting is on.
/// It stops the Mac sleeping from inactivity; closing the lid still sleeps it.
@MainActor
@Observable
final class AwakeKeeper {
    @ObservationIgnored private let store: AgentStore
    @ObservationIgnored private var assertion = IOPMAssertionID(0)
    private(set) var isHolding = false
    /// Agents working right now, for the toolbar pill.
    private(set) var working = 0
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
    }

    func update() {
        working = store.agents.filter { $0.isWorking || !$0.backgroundTasks.isEmpty }.count
        let want = store.settings.keepAwakeWhileWorking == true && working > 0
        if want { acquire() } else { release() }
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
}
