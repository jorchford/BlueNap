//
//  PowerScheduleModels.swift
//  Bluesnooze
//
//  Created on 2026-12-15.
//

import Foundation

/// Supported macOS IOKit / pmset scheduled power event types.
enum PowerEventType: String, Codable, CaseIterable, Identifiable, Sendable {
    case wakeOrPowerOn = "wakepoweron"
    case wake
    case powerOn = "poweron"
    case sleep
    case shutdown
    case restart

    var id: String {
        rawValue
    }

    init?(ioKitKey: String) {
        switch ioKitKey.lowercased() {
        case "wakepoweron", "wakeorpoweron":
            self = .wakeOrPowerOn
        case "wake":
            self = .wake
        case "poweron":
            self = .powerOn
        case "sleep":
            self = .sleep
        case "shutdown":
            self = .shutdown
        case "restart":
            self = .restart
        default:
            return nil
        }
    }

    /// CLI token accepted by `/usr/bin/pmset schedule` and `/usr/bin/pmset repeat`.
    var pmsetArgument: String {
        switch self {
        case .wakeOrPowerOn: "wakeorpoweron"
        case .wake: "wake"
        case .powerOn: "poweron"
        case .sleep: "sleep"
        case .shutdown: "shutdown"
        case .restart: "restart"
        }
    }

    /// Whether this event occupies the `RepeatingPowerOn` slot (`true`) or `RepeatingPowerOff` slot (`false`).
    var isPowerOnSlot: Bool {
        switch self {
        case .wakeOrPowerOn, .wake, .powerOn:
            true
        case .sleep, .shutdown, .restart:
            false
        }
    }

    var iconName: String {
        switch self {
        case .wakeOrPowerOn: "bolt.badge.clock.fill"
        case .wake: "sun.horizon.fill"
        case .powerOn: "power.circle.fill"
        case .sleep: "moon.zzz.fill"
        case .shutdown: "power"
        case .restart: "arrow.clockwise.circle.fill"
        }
    }

    var localizedName: String {
        switch self {
        case .wakeOrPowerOn:
            NSLocalizedString("Wake or Power On", comment: "")
        case .wake:
            NSLocalizedString("Wake from Sleep", comment: "")
        case .powerOn:
            NSLocalizedString("Power On", comment: "")
        case .sleep:
            NSLocalizedString("Sleep", comment: "")
        case .shutdown:
            NSLocalizedString("Shut Down", comment: "")
        case .restart:
            NSLocalizedString("Restart", comment: "")
        }
    }
}

struct PowerWeekdayOption: Sendable {
    let bit: Int
    let pmsetChar: String
    let shortKey: String
}

/// Trigger timing for a scheduled macOS power event.
enum PowerScheduleTrigger: Codable, Equatable, Hashable, Sendable {
    /// Repeating rule stored as `weekdays` bitmask (`M=1..U=64`) and minutes since midnight (`0..<1440`).
    case repeating(weekdaysMask: Int, minutesFromMidnight: Int)
    /// One-time scheduled event stored at integer-second precision.
    case oneTime(date: Date)

    static let allDaysMask = 0x7F
    static let weekdaysOnlyMask = 0x1F
    static let weekendsOnlyMask = 0x60

    static let weekdayBits: [PowerWeekdayOption] = [
        PowerWeekdayOption(bit: 1 << 0, pmsetChar: "M", shortKey: "Mon"),
        PowerWeekdayOption(bit: 1 << 1, pmsetChar: "T", shortKey: "Tue"),
        PowerWeekdayOption(bit: 1 << 2, pmsetChar: "W", shortKey: "Wed"),
        PowerWeekdayOption(bit: 1 << 3, pmsetChar: "R", shortKey: "Thu"),
        PowerWeekdayOption(bit: 1 << 4, pmsetChar: "F", shortKey: "Fri"),
        PowerWeekdayOption(bit: 1 << 5, pmsetChar: "S", shortKey: "Sat"),
        PowerWeekdayOption(bit: 1 << 6, pmsetChar: "U", shortKey: "Sun")
    ]

    var isRepeating: Bool {
        if case .repeating = self {
            return true
        }
        return false
    }

    func isExpired(referenceDate: Date = Date()) -> Bool {
        switch self {
        case .repeating:
            false
        case let .oneTime(date):
            date < referenceDate
        }
    }

    /// Formats `MTWRFSU` weekday string for `/usr/bin/pmset repeat`.
    static func pmsetWeekdaysString(from mask: Int) -> String {
        let clamped = mask & allDaysMask
        let result = weekdayBits.compactMap { clamped & $0.bit != 0 ? $0.pmsetChar : nil }.joined()
        return result.isEmpty ? "MTWRFSU" : result
    }

    /// Formats `HH:mm:00` time string for `/usr/bin/pmset repeat`.
    static func pmsetTimeString(from minutesFromMidnight: Int) -> String {
        let safe = max(0, min(1439, minutesFromMidnight))
        return String(format: "%02d:%02d:00", safe / 60, safe % 60)
    }

    /// Formats `"MM/dd/yy HH:mm:ss"` in current system time zone for `/usr/bin/pmset schedule`.
    static func pmsetDateString(from date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "MM/dd/yy HH:mm:ss"
        return formatter.string(from: date)
    }

    /// Rolls an expired one-time date forward to the next upcoming occurrence of its `HH:mm:ss`.
    static func nextUpcomingDate(preservingTimeOf original: Date, after now: Date = Date()) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let timeComponents = calendar.dateComponents([.hour, .minute, .second], from: original)
        var todayCandidateComponents = calendar.dateComponents([.year, .month, .day], from: now)
        todayCandidateComponents.hour = timeComponents.hour ?? 8
        todayCandidateComponents.minute = timeComponents.minute ?? 0
        todayCandidateComponents.second = timeComponents.second ?? 0

        if let todayCandidate = calendar.date(from: todayCandidateComponents),
           todayCandidate.timeIntervalSince(now) > 15 {
            return todayCandidate
        }
        if let todayCandidate = calendar.date(from: todayCandidateComponents),
           let tomorrowCandidate = calendar.date(byAdding: .day, value: 1, to: todayCandidate) {
            return tomorrowCandidate
        }
        return now.addingTimeInterval(3600)
    }

    var localizedScheduleSummary: String {
        switch self {
        case let .repeating(mask, minutes):
            let safe = max(0, min(1439, minutes))
            let timeStr = String(format: "%02d:%02d", safe / 60, safe % 60)
            let daysText = Self.localizedWeekdaysText(from: mask)
            return "\(daysText) \(timeStr)"
        case let .oneTime(date):
            let formatter = DateFormatter()
            formatter.locale = AppLanguage.current.locale ?? .current
            formatter.timeZone = .current
            formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
            return formatter.string(from: date)
        }
    }

    static func localizedWeekdaysText(from mask: Int) -> String {
        let normalized = mask & allDaysMask
        if normalized == allDaysMask || normalized == 0 {
            return NSLocalizedString("Every Day", comment: "")
        }
        if normalized == weekdaysOnlyMask {
            return NSLocalizedString("Weekdays", comment: "")
        }
        if normalized == weekendsOnlyMask {
            return NSLocalizedString("Weekends", comment: "")
        }
        let separator = AppLanguage.effectiveLanguageCode == "en" ? ", " : "、"
        return weekdayBits
            .filter { normalized & $0.bit != 0 }
            .map { NSLocalizedString($0.shortKey, comment: "") }
            .joined(separator: separator)
    }
}

enum PowerScheduleState: String, Codable, Sendable {
    case active
    case disabled
    case trashed
}

enum PowerScheduleCategory: String, Codable, Sendable {
    case userOrApp
    case systemBackground
}

enum PowerScheduleFilter: String, CaseIterable, Identifiable, Sendable {
    case focused
    case all
    case system

    var id: String {
        rawValue
    }

    var localizedTitle: String {
        switch self {
        case .focused:
            NSLocalizedString("User & Apps", comment: "")
        case .all:
            NSLocalizedString("All Schedules", comment: "")
        case .system:
            NSLocalizedString("System Wakes", comment: "")
        }
    }
}

/// Unified model representing an active, disabled, or trashed macOS power schedule item.
struct PowerScheduleItem: Identifiable, Codable, Equatable, Sendable {
    var id: String
    var eventType: PowerEventType
    var trigger: PowerScheduleTrigger
    var scheduledBy: String
    var appPID: Int?
    var isUserVisible: Bool
    var state: PowerScheduleState
    var updatedAt: Date?

    /// Stable fingerprint matching identical system schedules across reloads.
    var fingerprint: String {
        switch trigger {
        case let .repeating(mask, minutes):
            let slot = eventType.isPowerOnSlot ? "on" : "off"
            return "repeat:\(slot):\(eventType.rawValue):\(mask):\(minutes)"
        case let .oneTime(date):
            let sec = Int64(date.timeIntervalSince1970.rounded())
            return "once:\(eventType.rawValue):\(sec):\(scheduledBy)"
        }
    }

    var category: PowerScheduleCategory {
        if trigger.isRepeating || state == .disabled {
            return .userOrApp
        }
        let owner = scheduledBy.trimmingCharacters(in: .whitespacesAndNewlines)
        if owner.isEmpty || owner == "pmset" || owner.localizedCaseInsensitiveContains("bluenap") {
            return .userOrApp
        }
        if owner.hasPrefix("com.apple.alarm.user-invisible") || (!isUserVisible && owner.hasPrefix("com.apple.")) {
            return .systemBackground
        }
        if owner.hasPrefix("com.apple.") {
            return .systemBackground
        }
        return .userOrApp
    }

    /// Human-readable source description for hidden macOS reverse-DNS identifiers.
    var friendlySourceTitle: String {
        if trigger.isRepeating {
            return NSLocalizedString("macOS Repeating Power Rule (pmset)", comment: "")
        }
        let owner = scheduledBy.trimmingCharacters(in: .whitespacesAndNewlines)
        if owner.isEmpty || owner == "pmset" {
            return NSLocalizedString("User Power Schedule (pmset)", comment: "")
        }
        if owner.localizedCaseInsensitiveContains("bluenap") {
            return NSLocalizedString("Created via BlueNap", comment: "")
        }
        if owner.contains("backupd") || owner.localizedCaseInsensitiveContains("timemachine") {
            return NSLocalizedString("Time Machine Auto-Backup Wake", comment: "")
        }
        if owner.contains("notes") || owner.contains("StatusKit") {
            return NSLocalizedString("Apple Notes / StatusKit Sync Wake", comment: "")
        }
        if owner.contains("acmd.alarm") {
            return NSLocalizedString("macOS ACMD Maintenance Alarm", comment: "")
        }
        if owner.contains("findmy") || owner.contains("searchparty") {
            return NSLocalizedString("Find My Background Beacon Wake", comment: "")
        }
        if owner.contains("calaccessd") || owner.contains("Calendar") || owner.contains("remindd") {
            return NSLocalizedString("Calendar / Reminders Alarm Wake", comment: "")
        }
        if owner.hasPrefix("com.apple.alarm.user-invisible-") {
            let trimmed = owner.replacingOccurrences(of: "com.apple.alarm.user-invisible-", with: "")
            return String(format: NSLocalizedString("macOS Hidden Alarm (%@)", comment: ""), trimmed)
        }
        return owner
    }
}
