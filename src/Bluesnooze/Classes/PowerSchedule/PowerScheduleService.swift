//
//  PowerScheduleService.swift
//  Bluesnooze
//
//  Created on 2026-12-15.
//

import Cocoa
import Foundation
import IOKit.pwr_mgt

struct PowerScheduleSnapshot: Sendable {
    var activeAndDisabledItems: [PowerScheduleItem] = []
    var trashedItems: [PowerScheduleItem] = []

    var activeCount: Int {
        activeAndDisabledItems.filter { $0.state == .active }.count
    }

    var disabledCount: Int {
        activeAndDisabledItems.filter { $0.state == .disabled }.count
    }

    var systemWakeCount: Int {
        activeAndDisabledItems.filter { $0.category == .systemBackground }.count
    }

    var focusedCount: Int {
        activeAndDisabledItems.filter { $0.category == .userOrApp }.count
    }

    func items(matching filter: PowerScheduleFilter) -> [PowerScheduleItem] {
        switch filter {
        case .focused:
            activeAndDisabledItems.filter { $0.category == .userOrApp }
        case .all:
            activeAndDisabledItems
        case .system:
            activeAndDisabledItems.filter { $0.category == .systemBackground }
        }
    }
}

struct PowerScheduleActionOutcome: Sendable {
    var snapshot: PowerScheduleSnapshot
    var message: String
}

private struct PersistentScheduleStore: Codable, Sendable {
    var disabledItems: [PowerScheduleItem] = []
    var trashedItems: [PowerScheduleItem] = []
}

/// Reads macOS scheduled power events in-memory and manages disable/trash/restore lifecycle via `/usr/bin/pmset`.
actor PowerScheduleService {
    static let shared = PowerScheduleService()

    private let autoWakePlistPath = "/Library/Preferences/SystemConfiguration/com.apple.AutoWake.plist"
    private let storeURL: URL

    init(customStoreURL: URL? = nil) {
        if let customStoreURL {
            storeURL = customStoreURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
            storeURL = appSupport
                .appendingPathComponent("BlueNap", isDirectory: true)
                .appendingPathComponent("power-schedules-store.json")
        }
    }

    // MARK: - Snapshot Reading (0 Subprocesses)

    func loadSnapshot() -> PowerScheduleSnapshot {
        if CommandLine.arguments.contains("--demo") {
            return Self.makeDemoSnapshot()
        }

        let liveItems = readLiveSystemSchedules()
        var store = loadStore()

        let liveFingerprints = Set(liveItems.map(\.fingerprint))
        let beforeCount = store.disabledItems.count
        store.disabledItems.removeAll { liveFingerprints.contains($0.fingerprint) }
        if store.disabledItems.count != beforeCount {
            try? saveStore(store)
        }

        var combined = liveItems + store.disabledItems
        combined.sort(by: Self.sortScheduleItems)
        let sortedTrash = store.trashedItems.sorted { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }
        return PowerScheduleSnapshot(activeAndDisabledItems: combined, trashedItems: sortedTrash)
    }

    private func readLiveSystemSchedules() -> [PowerScheduleItem] {
        var results: [PowerScheduleItem] = []
        var seenFingerprints = Set<String>()
        let plistDict = readAutoWakePlist()

        for key in ["RepeatingPowerOn", "RepeatingPowerOff"] {
            if let repDict = plistDict?[key] as? [String: Any],
               let typeRaw = repDict["eventtype"] as? String,
               let eventType = PowerEventType(ioKitKey: typeRaw),
               let weekdays = (repDict["weekdays"] as? NSNumber)?.intValue,
               let minutes = (repDict["time"] as? NSNumber)?.intValue {
                let trigger = PowerScheduleTrigger.repeating(weekdaysMask: weekdays, minutesFromMidnight: minutes)
                var item = PowerScheduleItem(
                    id: "",
                    eventType: eventType,
                    trigger: trigger,
                    scheduledBy: "pmset",
                    appPID: nil,
                    isUserVisible: true,
                    state: .active,
                    updatedAt: nil
                )
                item.id = item.fingerprint
                seenFingerprints.insert(item.fingerprint)
                results.append(item)
            }
        }

        if let ioEvents = IOPMCopyScheduledPowerEvents()?.takeRetainedValue() as? [[String: Any]] {
            for dict in ioEvents {
                if let item = Self.parseOneTimeDictionary(dict), seenFingerprints.insert(item.fingerprint).inserted {
                    results.append(item)
                }
            }
        }

        for key in ["wake", "poweron", "wakepoweron", "sleep", "shutdown", "restart"] {
            if let entries = plistDict?[key] as? [[String: Any]] {
                for dict in entries {
                    if let item = Self.parseOneTimeDictionary(dict, fallbackTypeKey: key),
                       seenFingerprints.insert(item.fingerprint).inserted {
                        results.append(item)
                    }
                }
            }
        }

        return results
    }

    private func readAutoWakePlist() -> [String: Any]? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: autoWakePlistPath)),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
        else {
            return nil
        }
        return plist
    }

    // MARK: - Lifecycle Actions

    func disable(_ item: PowerScheduleItem) async throws -> PowerScheduleActionOutcome {
        guard item.state == .active else {
            return PowerScheduleActionOutcome(
                snapshot: loadSnapshot(),
                message: NSLocalizedString("Schedule is already disabled.", comment: "")
            )
        }

        let cmd = Self.buildCancelCommand(for: item, activeItems: readLiveSystemSchedules())
        try await executePrivilegedCommand(cmd)

        var store = loadStore()
        var disabledCopy = item
        disabledCopy.state = .disabled
        disabledCopy.updatedAt = Date()
        disabledCopy.id = "disabled:\(UUID().uuidString)"
        store.disabledItems.removeAll { $0.fingerprint == item.fingerprint }
        store.disabledItems.insert(disabledCopy, at: 0)
        try saveStore(store)

        return PowerScheduleActionOutcome(
            snapshot: loadSnapshot(),
            message: NSLocalizedString("Schedule turned off and saved. You can restore it anytime.", comment: "")
        )
    }

    func enable(_ item: PowerScheduleItem) async throws -> PowerScheduleActionOutcome {
        let outcome = try await applyScheduleToSystem(item)
        var store = loadStore()
        store.disabledItems.removeAll { $0.id == item.id || $0.fingerprint == item.fingerprint }
        if let displaced = outcome.displacedRepeatingItem {
            store.disabledItems.removeAll { $0.fingerprint == displaced.fingerprint }
            store.disabledItems.insert(displaced, at: 0)
        }
        try saveStore(store)

        let msg = outcome.rolledForwardDateText.map {
            String(format: NSLocalizedString("Original time had passed; restored for %@.", comment: ""), $0)
        } ?? NSLocalizedString("Schedule restored and active.", comment: "")
        return PowerScheduleActionOutcome(snapshot: loadSnapshot(), message: msg)
    }

    func moveToTrash(_ item: PowerScheduleItem) async throws -> PowerScheduleActionOutcome {
        var store = loadStore()
        if item.state == .active {
            let cmd = Self.buildCancelCommand(for: item, activeItems: readLiveSystemSchedules())
            try await executePrivilegedCommand(cmd)
        } else {
            store.disabledItems.removeAll { $0.id == item.id || $0.fingerprint == item.fingerprint }
        }

        var trashedCopy = item
        trashedCopy.state = .trashed
        trashedCopy.updatedAt = Date()
        trashedCopy.id = "trash:\(UUID().uuidString)"
        store.trashedItems.insert(trashedCopy, at: 0)
        try saveStore(store)

        return PowerScheduleActionOutcome(
            snapshot: loadSnapshot(),
            message: NSLocalizedString("Moved to backup trash. Click Restore anytime to bring it back.", comment: "")
        )
    }

    func moveBatchToTrash(_ items: [PowerScheduleItem]) async throws -> PowerScheduleActionOutcome {
        guard !items.isEmpty else {
            return PowerScheduleActionOutcome(snapshot: loadSnapshot(), message: "")
        }

        let activeTargets = items.filter { $0.state == .active }
        if !activeTargets.isEmpty {
            let cmd = Self.buildBatchCancelCommand(for: activeTargets, activeItems: readLiveSystemSchedules())
            try await executePrivilegedCommand(cmd)
        }

        var store = loadStore()
        let disabledIDs = Set(items.filter { $0.state == .disabled }.map(\.id))
        store.disabledItems.removeAll { disabledIDs.contains($0.id) }

        let now = Date()
        for item in items.reversed() {
            var trashedCopy = item
            trashedCopy.state = .trashed
            trashedCopy.updatedAt = now
            trashedCopy.id = "trash:\(UUID().uuidString)"
            store.trashedItems.insert(trashedCopy, at: 0)
        }
        try saveStore(store)

        let msg = String(format: NSLocalizedString("Moved %d schedules to backup trash.", comment: ""), items.count)
        return PowerScheduleActionOutcome(snapshot: loadSnapshot(), message: msg)
    }

    func restoreFromTrash(_ item: PowerScheduleItem) async throws -> PowerScheduleActionOutcome {
        let outcome = try await applyScheduleToSystem(item)
        var store = loadStore()
        store.trashedItems.removeAll { $0.id == item.id }
        if let displaced = outcome.displacedRepeatingItem {
            store.disabledItems.removeAll { $0.fingerprint == displaced.fingerprint }
            store.disabledItems.insert(displaced, at: 0)
        }
        try saveStore(store)

        let msg = outcome.rolledForwardDateText.map {
            String(format: NSLocalizedString("Original time had passed; restored for %@.", comment: ""), $0)
        } ?? NSLocalizedString("Schedule restored to macOS.", comment: "")
        return PowerScheduleActionOutcome(snapshot: loadSnapshot(), message: msg)
    }

    func deletePermanently(_ item: PowerScheduleItem) throws -> PowerScheduleActionOutcome {
        var store = loadStore()
        store.trashedItems.removeAll { $0.id == item.id }
        try saveStore(store)
        return PowerScheduleActionOutcome(
            snapshot: loadSnapshot(),
            message: NSLocalizedString("Permanently removed from backup trash.", comment: "")
        )
    }

    func emptyTrash() throws -> PowerScheduleActionOutcome {
        var store = loadStore()
        store.trashedItems.removeAll()
        try saveStore(store)
        return PowerScheduleActionOutcome(
            snapshot: loadSnapshot(),
            message: NSLocalizedString("Backup trash emptied.", comment: "")
        )
    }

    func createSchedule(eventType: PowerEventType, trigger: PowerScheduleTrigger) async throws -> PowerScheduleActionOutcome {
        let draft = PowerScheduleItem(
            id: UUID().uuidString,
            eventType: eventType,
            trigger: trigger,
            scheduledBy: trigger.isRepeating ? "pmset" : "com.needai.bluenap",
            appPID: nil,
            isUserVisible: true,
            state: .active,
            updatedAt: Date()
        )
        let outcome = try await applyScheduleToSystem(draft)
        if let displaced = outcome.displacedRepeatingItem {
            var store = loadStore()
            store.disabledItems.removeAll { $0.fingerprint == displaced.fingerprint }
            store.disabledItems.insert(displaced, at: 0)
            try saveStore(store)
        }
        return PowerScheduleActionOutcome(
            snapshot: loadSnapshot(),
            message: NSLocalizedString("New power schedule added.", comment: "")
        )
    }

    // MARK: - Internal Helpers

    private struct ApplyResult {
        var rolledForwardDateText: String?
        var displacedRepeatingItem: PowerScheduleItem?
    }

    private func applyScheduleToSystem(_ item: PowerScheduleItem) async throws -> ApplyResult {
        let liveItems = readLiveSystemSchedules()
        var effectiveItem = item
        var rolledText: String?
        var displaced: PowerScheduleItem?

        switch item.trigger {
        case .repeating:
            if let existingSameSlot = liveItems.first(where: {
                $0.trigger.isRepeating && $0.eventType.isPowerOnSlot == item.eventType.isPowerOnSlot && $0.fingerprint != item.fingerprint
            }) {
                var backup = existingSameSlot
                backup.state = .disabled
                backup.updatedAt = Date()
                backup.id = "disabled:\(UUID().uuidString)"
                displaced = backup
            }
        case let .oneTime(date):
            if date <= Date() {
                let nextDate = PowerScheduleTrigger.nextUpcomingDate(preservingTimeOf: date)
                effectiveItem.trigger = .oneTime(date: nextDate)
                rolledText = effectiveItem.trigger.localizedScheduleSummary
            }
        }

        let cmd = Self.buildApplyCommand(for: effectiveItem, activeItems: liveItems)
        try await executePrivilegedCommand(cmd)
        return ApplyResult(rolledForwardDateText: rolledText, displacedRepeatingItem: displaced)
    }

    private func executePrivilegedCommand(_ shellCommand: String) async throws {
        guard !shellCommand.isEmpty else { return }
        let scriptSource = Self.appleScriptPrivilegeWrapper(for: shellCommand)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                var errorInfo: NSDictionary?
                if let appleScript = NSAppleScript(source: scriptSource) {
                    _ = appleScript.executeAndReturnError(&errorInfo)
                    if let error = errorInfo {
                        let msg = error[NSAppleScript.errorMessage] as? String
                            ?? NSLocalizedString("Authorization failed", comment: "")
                        continuation.resume(
                            throwing: NSError(
                                domain: "BlueNap.PowerScheduleService",
                                code: 1,
                                userInfo: [NSLocalizedDescriptionKey: msg]
                            )
                        )
                        return
                    }
                }
                continuation.resume(returning: ())
            }
        }
    }

    private func loadStore() -> PersistentScheduleStore {
        guard let data = try? Data(contentsOf: storeURL),
              let decoded = try? JSONDecoder().decode(PersistentScheduleStore.self, from: data)
        else {
            return PersistentScheduleStore()
        }
        return decoded
    }

    private func saveStore(_ store: PersistentScheduleStore) throws {
        let dir = storeURL.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let data = try JSONEncoder().encode(store)
        try data.write(to: storeURL, options: .atomic)
    }
}
