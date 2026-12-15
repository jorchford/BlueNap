//
//  StartupManagerService.swift
//  Bluesnooze
//
//  Created on 2026-12-15.
//

import Cocoa
import Darwin
import Foundation

struct StartupActionOutcome: Sendable {
    var snapshot: StartupSnapshot
    var message: String
}

struct StartupVaultIndex: Codable, Sendable {
    var disabledItems: [StartupProgramItem] = []
    var trashedItems: [StartupProgramItem] = []
}

/// Manages macOS Startup Programs & Launchd Timed Agents with lossless `.plist` backup and restore.
actor StartupManagerService {
    static let shared = StartupManagerService()

    let vaultDir: URL
    let filesDir: URL
    let indexURL: URL

    init(customVaultDir: URL? = nil) {
        if let customVaultDir {
            vaultDir = customVaultDir
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
            vaultDir = appSupport
                .appendingPathComponent("BlueNap", isDirectory: true)
                .appendingPathComponent("startup-vault", isDirectory: true)
        }
        filesDir = vaultDir.appendingPathComponent("files", isDirectory: true)
        indexURL = vaultDir.appendingPathComponent("index.json")
    }

    func loadSnapshot(onlyTimed: Bool = false) -> StartupSnapshot {
        if CommandLine.arguments.contains("--demo") {
            return Self.makeDemoSnapshot(onlyTimed: onlyTimed)
        }

        let liveItems = LaunchdInspector.scanAllLiveItems()
        var index = loadIndex()

        let liveConfigPaths = Set(liveItems.map(\.configPath))
        let oldDisabledCount = index.disabledItems.count
        index.disabledItems.removeAll { item in
            if liveConfigPaths.contains(item.configPath) {
                removeVaultFile(named: item.vaultFileName)
                return true
            }
            return false
        }
        if index.disabledItems.count != oldDisabledCount {
            try? saveIndex(index)
        }

        var combined = liveItems + index.disabledItems
        var trashed = index.trashedItems

        if onlyTimed {
            combined = combined.filter(\.hasTimerTrigger)
            trashed = trashed.filter(\.hasTimerTrigger)
        }

        combined.sort(by: Self.sortItems)
        trashed.sort { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }
        return StartupSnapshot(items: combined, trashedItems: trashed)
    }

    func disable(_ item: StartupProgramItem, onlyTimed: Bool = false) async throws -> StartupActionOutcome {
        if item.domain == .appEmbedded {
            try await setLaunchctlEnabled(false, for: item)
            return StartupActionOutcome(
                snapshot: loadSnapshot(onlyTimed: onlyTimed),
                message: NSLocalizedString("Startup item turned off.", comment: "")
            )
        }

        let vaultName = try archivePlistToVault(from: item.configPath, requiresAdmin: item.domain.requiresAdmin)
        try await unloadAndRemoveOriginalPlist(for: item)

        var index = loadIndex()
        var copy = item
        copy.isEnabled = false
        copy.runningPID = nil
        copy.vaultFileName = vaultName
        copy.updatedAt = Date()
        index.disabledItems.removeAll { $0.configPath == item.configPath }
        index.disabledItems.insert(copy, at: 0)
        try saveIndex(index)

        return StartupActionOutcome(
            snapshot: loadSnapshot(onlyTimed: onlyTimed),
            message: NSLocalizedString("Turned off and backed up. Click Restore anytime to re-enable.", comment: "")
        )
    }

    func enable(_ item: StartupProgramItem, onlyTimed: Bool = false) async throws -> StartupActionOutcome {
        if item.domain == .appEmbedded || item.vaultFileName == nil {
            try await setLaunchctlEnabled(true, for: item)
            return StartupActionOutcome(
                snapshot: loadSnapshot(onlyTimed: onlyTimed),
                message: NSLocalizedString("Startup item restored and enabled.", comment: "")
            )
        }

        try await restorePlistFromVault(item)
        var index = loadIndex()
        index.disabledItems.removeAll { $0.id == item.id || $0.configPath == item.configPath }
        removeVaultFile(named: item.vaultFileName)
        try saveIndex(index)

        return StartupActionOutcome(
            snapshot: loadSnapshot(onlyTimed: onlyTimed),
            message: NSLocalizedString("Restored to original location and enabled.", comment: "")
        )
    }

    func moveToTrash(_ item: StartupProgramItem, onlyTimed: Bool = false) async throws -> StartupActionOutcome {
        guard item.domain.canDeleteFile else {
            return try await disable(item, onlyTimed: onlyTimed)
        }

        var index = loadIndex()
        var vaultName = item.vaultFileName

        if vaultName == nil, FileManager.default.fileExists(atPath: item.configPath) {
            vaultName = try archivePlistToVault(from: item.configPath, requiresAdmin: item.domain.requiresAdmin)
            try await unloadAndRemoveOriginalPlist(for: item)
        } else {
            index.disabledItems.removeAll { $0.id == item.id || $0.configPath == item.configPath }
        }

        var trashed = item
        trashed.isEnabled = false
        trashed.isTrashed = true
        trashed.runningPID = nil
        trashed.vaultFileName = vaultName
        trashed.updatedAt = Date()
        trashed.id = "trash:\(UUID().uuidString)"
        index.trashedItems.insert(trashed, at: 0)
        try saveIndex(index)

        return StartupActionOutcome(
            snapshot: loadSnapshot(onlyTimed: onlyTimed),
            message: NSLocalizedString("Moved to backup trash. You can restore it to its original path anytime.", comment: "")
        )
    }

    func restoreFromTrash(_ item: StartupProgramItem, onlyTimed: Bool = false) async throws -> StartupActionOutcome {
        try await restorePlistFromVault(item)
        var index = loadIndex()
        index.trashedItems.removeAll { $0.id == item.id }
        removeVaultFile(named: item.vaultFileName)
        try saveIndex(index)

        return StartupActionOutcome(
            snapshot: loadSnapshot(onlyTimed: onlyTimed),
            message: NSLocalizedString("Restored to original location and enabled.", comment: "")
        )
    }

    func deletePermanently(_ item: StartupProgramItem, onlyTimed: Bool = false) throws -> StartupActionOutcome {
        var index = loadIndex()
        index.trashedItems.removeAll { $0.id == item.id }
        removeVaultFile(named: item.vaultFileName)
        try saveIndex(index)
        return StartupActionOutcome(
            snapshot: loadSnapshot(onlyTimed: onlyTimed),
            message: NSLocalizedString("Permanently removed from backup trash.", comment: "")
        )
    }

    func emptyTrash(onlyTimed: Bool = false) throws -> StartupActionOutcome {
        var index = loadIndex()
        if onlyTimed {
            let toRemove = index.trashedItems.filter(\.hasTimerTrigger)
            toRemove.forEach { removeVaultFile(named: $0.vaultFileName) }
            index.trashedItems.removeAll(where: \.hasTimerTrigger)
        } else {
            index.trashedItems.forEach { removeVaultFile(named: $0.vaultFileName) }
            index.trashedItems.removeAll()
        }
        try saveIndex(index)
        return StartupActionOutcome(
            snapshot: loadSnapshot(onlyTimed: onlyTimed),
            message: NSLocalizedString("Backup trash emptied.", comment: "")
        )
    }
}
