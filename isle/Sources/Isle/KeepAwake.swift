import Foundation
import IOKit.pwr_mgt

enum KeepAwake: Equatable {
    case off
    case until(Date, hours: Int)
    case forever

    var isOn: Bool { self != .off }

    static func left(_ seconds: TimeInterval, short: Bool) -> String {
        let minutes = max(0, Int(seconds / 60))
        if short { return String(format: "%d:%02d", minutes / 60, minutes % 60) }
        return minutes >= 60 ? "\(minutes / 60) ч \(minutes % 60) мин" : "\(minutes) мин"
    }
}

@MainActor
enum AwakeAssertion {
    private static var id: IOPMAssertionID = 0

    static func apply(_ state: KeepAwake) {
        if state.isOn, id == 0 {
            IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), "Isle: экран не гаснет" as CFString, &id)
        } else if !state.isOn, id != 0 {
            IOPMAssertionRelease(id)
            id = 0
        }
    }
}
