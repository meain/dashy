import DashyCore
import Foundation
import IOKit.pwr_mgt

/// Holds a "no idle sleep" power assertion while any agent is working, if the setting is on.
/// It stops the Mac sleeping from inactivity; closing the lid still sleeps it.
@MainActor
final class AwakeKeeper {
    private let store: AgentStore
    private var assertion = IOPMAssertionID(0)
    private(set) var isHolding = false
    private var timer: Timer?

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
        let want = store.settings.keepAwakeWhileWorking == true && store.agents.contains { $0.isWorking }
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
