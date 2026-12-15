//
//  PowerScheduleService+Commands.swift
//  Bluesnooze
//
//  Created on 2026-12-15.
//

import Foundation

extension PowerScheduleService {
    func recordExternallyClearedToTrash(_ items: [PowerScheduleItem]) throws -> PowerScheduleSnapshot {
        var store = loadStore()
        let now = Date()
        for item in items.reversed() {
            var trashedCopy = item
            trashedCopy.state = .trashed
            trashedCopy.updatedAt = now
            trashedCopy.id = "trash:\(UUID().uuidString)"
            store.trashedItems.insert(trashedCopy, at: 0)
        }
        try saveStore(store)
        return loadSnapshot()
    }

    static func parseOneTimeDictionary(_ dict: [String: Any], fallbackTypeKey: String? = nil) -> PowerScheduleItem? {
        let rawType = (dict["eventtype"] as? String) ?? fallbackTypeKey ?? ""
        guard let eventType = PowerEventType(ioKitKey: rawType),
              let rawDate = dict["time"] as? Date
        else {
            return nil
        }
        let normalizedDate = Date(timeIntervalSince1970: floor(rawDate.timeIntervalSince1970))
        let owner = (dict["scheduledby"] as? String) ?? ""
        let pid = (dict["appPID"] as? NSNumber)?.intValue
        let visible = (dict["UserVisible"] as? Bool) ?? ((dict["UserVisible"] as? NSNumber)?.boolValue) ?? true

        var item = PowerScheduleItem(
            id: "",
            eventType: eventType,
            trigger: .oneTime(date: normalizedDate),
            scheduledBy: owner,
            appPID: pid,
            isUserVisible: visible,
            state: .active,
            updatedAt: nil
        )
        item.id = item.fingerprint
        return item
    }

    static func buildApplyCommand(for item: PowerScheduleItem, activeItems: [PowerScheduleItem]) -> String {
        switch item.trigger {
        case let .repeating(mask, minutes):
            let currentArg = "\(item.eventType.pmsetArgument) " +
                "\(PowerScheduleTrigger.pmsetWeekdaysString(from: mask)) " +
                "\(PowerScheduleTrigger.pmsetTimeString(from: minutes))"

            if let opposite = activeItems.first(where: {
                $0.state == .active && $0.trigger.isRepeating && $0.eventType.isPowerOnSlot != item.eventType.isPowerOnSlot
            }), case let .repeating(oppMask, oppMinutes) = opposite.trigger {
                let oppArg = "\(opposite.eventType.pmsetArgument) " +
                    "\(PowerScheduleTrigger.pmsetWeekdaysString(from: oppMask)) " +
                    "\(PowerScheduleTrigger.pmsetTimeString(from: oppMinutes))"
                let ordered = item.eventType.isPowerOnSlot ? "\(currentArg) \(oppArg)" : "\(oppArg) \(currentArg)"
                return "/usr/bin/pmset repeat \(ordered)"
            }
            return "/usr/bin/pmset repeat \(currentArg)"

        case let .oneTime(date):
            let dateStr = PowerScheduleTrigger.pmsetDateString(from: date)
            let owner = item.scheduledBy.trimmingCharacters(in: .whitespacesAndNewlines)
            if owner.isEmpty || owner == "pmset" {
                return "/usr/bin/pmset schedule \(item.eventType.pmsetArgument) \(shellQuote(dateStr))"
            }
            return "/usr/bin/pmset schedule \(item.eventType.pmsetArgument) \(shellQuote(dateStr)) \(shellQuote(owner))"
        }
    }

    static func buildCancelCommand(for item: PowerScheduleItem, activeItems: [PowerScheduleItem]) -> String {
        switch item.trigger {
        case .repeating:
            if let opposite = activeItems.first(where: {
                $0.state == .active && $0.trigger.isRepeating && $0.eventType.isPowerOnSlot != item.eventType.isPowerOnSlot
            }), case let .repeating(oppMask, oppMinutes) = opposite.trigger {
                let oppArg = "\(opposite.eventType.pmsetArgument) " +
                    "\(PowerScheduleTrigger.pmsetWeekdaysString(from: oppMask)) " +
                    "\(PowerScheduleTrigger.pmsetTimeString(from: oppMinutes))"
                return "/usr/bin/pmset repeat \(oppArg)"
            }
            return "/usr/bin/pmset repeat cancel"

        case let .oneTime(date):
            let dateStr = PowerScheduleTrigger.pmsetDateString(from: date)
            let owner = item.scheduledBy.trimmingCharacters(in: .whitespacesAndNewlines)
            if owner.isEmpty {
                return "/usr/bin/pmset schedule cancel \(item.eventType.pmsetArgument) \(shellQuote(dateStr))"
            }
            return "/usr/bin/pmset schedule cancel \(item.eventType.pmsetArgument) \(shellQuote(dateStr)) \(shellQuote(owner))"
        }
    }

    static func buildBatchCancelCommand(for targets: [PowerScheduleItem], activeItems: [PowerScheduleItem]) -> String {
        var remaining = activeItems
        var commands: [String] = []

        let activeOneTimes = activeItems.filter { !$0.trigger.isRepeating }
        let targetOneTimes = targets.filter { !$0.trigger.isRepeating }
        let cancelsAllOneTimes = !targetOneTimes.isEmpty && targetOneTimes.count >= activeOneTimes.count &&
            Set(activeOneTimes.map(\.fingerprint)).isSubset(of: Set(targetOneTimes.map(\.fingerprint)))

        if cancelsAllOneTimes {
            commands.append("/usr/bin/pmset schedule cancelall")
        } else {
            for oneTime in targetOneTimes {
                commands.append(buildCancelCommand(for: oneTime, activeItems: remaining))
                remaining.removeAll { $0.fingerprint == oneTime.fingerprint }
            }
        }

        let targetRepeating = targets.filter(\.trigger.isRepeating)
        for rep in targetRepeating {
            remaining.removeAll { $0.fingerprint == rep.fingerprint }
        }
        if !targetRepeating.isEmpty {
            if let survivor = remaining.first(where: \.trigger.isRepeating),
               case let .repeating(mask, mins) = survivor.trigger {
                let arg = "\(survivor.eventType.pmsetArgument) " +
                    "\(PowerScheduleTrigger.pmsetWeekdaysString(from: mask)) " +
                    "\(PowerScheduleTrigger.pmsetTimeString(from: mins))"
                commands.append("/usr/bin/pmset repeat \(arg)")
            } else {
                commands.append("/usr/bin/pmset repeat cancel")
            }
        }

        return commands.joined(separator: " && ")
    }

    static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func appleScriptPrivilegeWrapper(for shellCommand: String) -> String {
        let escaped = shellCommand
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "do shell script \"\(escaped)\" with administrator privileges"
    }

    static func sortScheduleItems(_ lhs: PowerScheduleItem, _ rhs: PowerScheduleItem) -> Bool {
        if lhs.trigger.isRepeating != rhs.trigger.isRepeating {
            return lhs.trigger.isRepeating
        }
        if lhs.state != rhs.state {
            return lhs.state == .active
        }
        switch (lhs.trigger, rhs.trigger) {
        case let (.repeating(_, lMin), .repeating(_, rMin)):
            return lMin < rMin
        case let (.oneTime(lDate), .oneTime(rDate)):
            return lDate < rDate
        default:
            return lhs.id < rhs.id
        }
    }

    static func makeDemoSnapshot() -> PowerScheduleSnapshot {
        let items: [PowerScheduleItem] = [
            PowerScheduleItem(
                id: "demo-1",
                eventType: .wakeOrPowerOn,
                trigger: .repeating(weekdaysMask: PowerScheduleTrigger.weekdaysOnlyMask, minutesFromMidnight: 8 * 60 + 30),
                scheduledBy: "pmset",
                appPID: nil,
                isUserVisible: true,
                state: .active,
                updatedAt: nil
            ),
            PowerScheduleItem(
                id: "demo-2",
                eventType: .shutdown,
                trigger: .repeating(weekdaysMask: PowerScheduleTrigger.allDaysMask, minutesFromMidnight: 23 * 60 + 30),
                scheduledBy: "pmset",
                appPID: nil,
                isUserVisible: true,
                state: .disabled,
                updatedAt: Date()
            ),
            PowerScheduleItem(
                id: "demo-3",
                eventType: .wake,
                trigger: .oneTime(date: Date().addingTimeInterval(7200)),
                scheduledBy: "com.apple.alarm.user-invisible-com.apple.acmd.alarm",
                appPID: 118,
                isUserVisible: false,
                state: .active,
                updatedAt: nil
            )
        ]
        let trash: [PowerScheduleItem] = [
            PowerScheduleItem(
                id: "demo-trash-1",
                eventType: .wake,
                trigger: .oneTime(date: Date().addingTimeInterval(-3600)),
                scheduledBy: "com.apple.alarm.user-invisible-com.apple.StatusKit.notes",
                appPID: 454,
                isUserVisible: false,
                state: .trashed,
                updatedAt: Date().addingTimeInterval(-600)
            )
        ]
        return PowerScheduleSnapshot(activeAndDisabledItems: items, trashedItems: trash)
    }
}
