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
    /// What the system may correct on its clock in that time. A phone takes longer than this to restart.
    private static let drift: TimeInterval = 30

    let at: Moment

    /// Both clocks must have moved alike. After a restart they differ by at least
    /// the time that the device had been running before it.
    func opens(at now: Moment) -> Bool {
        let passed = now.uptime - at.uptime
        return (0..<Self.lifetime).contains(passed) && abs(now.date.timeIntervalSince(at.date) - passed) < Self.drift
    }
}
