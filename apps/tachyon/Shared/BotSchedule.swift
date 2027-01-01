import Foundation

enum BotClock {
    static func date(_ string: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: string) ?? ISO8601DateFormatter().date(from: string)
    }

    static func display(_ string: String) -> String {
        guard let date = date(string) else { return string }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ja_JP")
        formatter.dateFormat = "M/d H:mm"
        return formatter.string(from: date)
    }
}

extension BotTriggers {
    /// Pick the description and date together. Recurring tasks and one-off
    /// reminders can arrive in different orders and time zones.
    var nextTask: (title: String, time: String)? {
        var candidates = followUps.map { (title: $0.reason, time: $0.dueAt) }
        if let schedule, let next = schedule.nextAt {
            candidates.append((schedule.task, next))
        }
        return candidates.compactMap { task in
            BotClock.date(task.time).map { (date: $0, task: task) }
        }.min { $0.date < $1.date }?.task
    }

    var summary: String {
        if paused {
            if let pausedUntil { return "\(BotClock.display(pausedUntil)) まで停止中" }
            return "自動実行を一時停止中"
        }
        if let nextTask { return "次の予定 \(BotClock.display(nextTask.time))" }
        if mailEnabled { return "Gmail の新着を確認" }
        return "予定と自動実行"
    }
}

/// A fixed calendar keeps the wall time independent of travel and daylight saving.
struct BotScheduleDraft {
    static let days = [("*", "毎日"), ("1-5", "平日"), ("1", "毎週月曜日"), ("2", "毎週火曜日"),
                       ("3", "毎週水曜日"), ("4", "毎週木曜日"), ("5", "毎週金曜日"),
                       ("6", "毎週土曜日"), ("0", "毎週日曜日")]
    static let clock = TimeZone.current
    private static func wallTime(_ hour: Int, _ minute: Int) -> Date {
        // Use a stable mid-month date, with the same wall clock for AppKit
        // accessibility and the picker. Only hour and minute go to the API.
        let parts = DateComponents(timeZone: clock, year: 2001, month: 1, day: 15,
                                   hour: hour, minute: minute)
        return Calendar(identifier: .gregorian).date(from: parts)!
    }
    var day = "1-5"
    var time = BotScheduleDraft.wallTime(9, 0)
    var timezone = TimeZone.current.identifier
    var task = ""
    var readsMail = false
    var customCron: String?

    init(schedule: BotSchedule?) {
        guard let schedule else { return }
        timezone = schedule.timezone
        task = schedule.task
        readsMail = schedule.readsMail
        let fields = schedule.cron.split(separator: " ").map(String.init)
        guard fields.count == 5, let minute = Int(fields[0]), let hour = Int(fields[1]),
              (0..<60).contains(minute), (0..<24).contains(hour),
              fields[2] == "*", fields[3] == "*", Self.days.contains(where: { $0.0 == fields[4] })
        else {
            customCron = schedule.cron
            return
        }
        day = fields[4]
        time = Self.wallTime(hour, minute)
    }

    var value: BotSchedule {
        let components = Calendar(identifier: .gregorian).dateComponents(in: Self.clock, from: time)
        let cron = customCron ?? "\(components.minute ?? 0) \(components.hour ?? 9) * * \(day)"
        return BotSchedule(cron: cron, timezone: timezone, task: task.trimmingCharacters(in: .whitespacesAndNewlines),
                           readsMail: readsMail)
    }

    var isValid: Bool { (1...2048).contains(value.task.utf8.count) }

    var label: String {
        if let customCron { return customCron }
        let dayName = Self.days.first { $0.0 == day }?.1 ?? day
        let components = Calendar(identifier: .gregorian).dateComponents(in: Self.clock, from: time)
        return dayName + String(format: " %02d:%02d", components.hour ?? 0, components.minute ?? 0)
    }
}
