//
//  StartupModels.swift
//  Bluesnooze
//
//  Created on 2026-12-15.
//

import Darwin
import Foundation

enum LaunchdDomain: String, Codable, CaseIterable, Identifiable, Sendable {
    case userAgent
    case systemAgent
    case systemDaemon
    case appEmbedded

    var id: String {
        rawValue
    }

    var requiresAdmin: Bool {
        switch self {
        case .userAgent:
            false
        case .systemAgent, .systemDaemon:
            true
        case .appEmbedded:
            false
        }
    }

    var canDeleteFile: Bool {
        self != .appEmbedded
    }

    var localizedName: String {
        switch self {
        case .userAgent:
            NSLocalizedString("User Agent", comment: "")
        case .systemAgent:
            NSLocalizedString("System Agent", comment: "")
        case .systemDaemon:
            NSLocalizedString("System Daemon", comment: "")
        case .appEmbedded:
            NSLocalizedString("App Login Item", comment: "")
        }
    }

    var launchctlDomainTarget: String {
        switch self {
        case .userAgent, .systemAgent, .appEmbedded:
            "gui/\(getuid())"
        case .systemDaemon:
            "system"
        }
    }
}

enum StartupTriggerKind: String, Codable, Sendable {
    case runAtLoad
    case keepAlive
    case timed
    case onDemand
    case loginItemApp

    var localizedName: String {
        switch self {
        case .runAtLoad:
            NSLocalizedString("Launch at Login", comment: "")
        case .keepAlive:
            NSLocalizedString("Keep Alive", comment: "")
        case .timed:
            NSLocalizedString("Scheduled Timer", comment: "")
        case .onDemand:
            NSLocalizedString("On Demand", comment: "")
        case .loginItemApp:
            NSLocalizedString("Embedded Helper", comment: "")
        }
    }
}

enum StartupFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case user
    case system
    case embedded
    case broken

    var id: String {
        rawValue
    }

    var localizedTitle: String {
        switch self {
        case .all:
            NSLocalizedString("All", comment: "")
        case .user:
            NSLocalizedString("User Agents", comment: "")
        case .system:
            NSLocalizedString("System Services", comment: "")
        case .embedded:
            NSLocalizedString("App Login Items", comment: "")
        case .broken:
            NSLocalizedString("Broken / Orphan", comment: "")
        }
    }
}

struct StartupProgramItem: Identifiable, Codable, Equatable, Sendable {
    var id: String
    var label: String
    var displayName: String
    var domain: LaunchdDomain
    var triggerKind: StartupTriggerKind
    var configPath: String
    var executablePath: String?
    var programArgumentsSummary: String?
    var hostAppPath: String?
    var executableExists: Bool
    var runningPID: Int?
    var isEnabled: Bool
    var isTrashed: Bool
    var isEmbeddedDaemon: Bool
    var hasTimerTrigger: Bool
    var scheduleSummary: String?
    var vaultFileName: String?
    var updatedAt: Date?

    var isBrokenOrphan: Bool {
        !isTrashed && executablePath != nil && !executableExists
    }

    var requiresAdminForToggle: Bool {
        domain.requiresAdmin || isEmbeddedDaemon
    }

    var effectiveLaunchctlTarget: String {
        if isEmbeddedDaemon || domain == .systemDaemon {
            return "system"
        }
        return "gui/\(getuid())"
    }

    var isAppleSystemItem: Bool {
        label.hasPrefix("com.apple.")
    }
}

struct StartupSnapshot: Sendable {
    var items: [StartupProgramItem] = []
    var trashedItems: [StartupProgramItem] = []

    var runningCount: Int {
        items.filter { $0.runningPID != nil && $0.isEnabled }.count
    }

    var enabledCount: Int {
        items.filter(\.isEnabled).count
    }

    var disabledCount: Int {
        items.filter { !$0.isEnabled }.count
    }

    var brokenCount: Int {
        items.filter(\.isBrokenOrphan).count
    }

    func filtered(by filter: StartupFilter, searchQuery: String) -> [StartupProgramItem] {
        let base: [StartupProgramItem] = switch filter {
        case .all:
            items
        case .user:
            items.filter { $0.domain == .userAgent }
        case .system:
            items.filter { $0.domain == .systemAgent || $0.domain == .systemDaemon }
        case .embedded:
            items.filter { $0.domain == .appEmbedded }
        case .broken:
            items.filter(\.isBrokenOrphan)
        }

        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return base }
        return base.filter { item in
            item.displayName.localizedCaseInsensitiveContains(trimmed)
                || item.label.localizedCaseInsensitiveContains(trimmed)
                || item.configPath.localizedCaseInsensitiveContains(trimmed)
                || (item.executablePath?.localizedCaseInsensitiveContains(trimmed) ?? false)
        }
    }
}
