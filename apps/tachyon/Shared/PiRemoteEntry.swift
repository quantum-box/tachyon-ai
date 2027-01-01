import Foundation

/// When the owner last opened Workspace with Face ID or the passcode. It spares
/// the question for 8 hours, also after the app was closed. It never counts as
/// the verification that an answer to the Mac needs.
struct PiRemoteEntry: Codable, Equatable {
    /// Two clocks, because a person can change the date, and a restart resets the other one.
    struct Moment: Codable, Equatable {
        var uptime: TimeInterval
        var date: Date

        /// Runs while the device sleeps.
        static var now: Moment {
            Moment(uptime: TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1_000_000_000, date: Date())
        }
    }

    static let lifetime: TimeInterval = 8 * 60 * 60

    let at: Moment

    func opens(at now: Moment) -> Bool {
        let valid = 0..<Self.lifetime
        return valid.contains(now.uptime - at.uptime) && valid.contains(now.date.timeIntervalSince(at.date))
    }
}
