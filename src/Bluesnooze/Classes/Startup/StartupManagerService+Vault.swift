//
//  StartupManagerService+Vault.swift
//  Bluesnooze
//
//  Created on 2026-12-15.
//

import Cocoa
import Foundation

extension StartupManagerService {
    func archivePlistToVault(from sourcePath: String, requiresAdmin: Bool) throws -> String {
        try ensureVaultDirs()
        let fileName = "\(UUID().uuidString).plist"
        let destURL = filesDir.appendingPathComponent(fileName)

        if let data = try? Data(contentsOf: URL(fileURLWithPath: sourcePath)) {
            try data.write(to: destURL, options: .atomic)
            return fileName
        }

        if requiresAdmin {
            let tmpPath = (NSTemporaryDirectory() as NSString).appendingPathComponent("bluenap_backup_\(fileName)")
            let cmd = "cp \(PowerScheduleService.shellQuote(sourcePath)) \(PowerScheduleService.shellQuote(tmpPath)) && " +
                "chmod 644 \(PowerScheduleService.shellQuote(tmpPath))"
            try runAdminShellSync(cmd)
            let data = try Data(contentsOf: URL(fileURLWithPath: tmpPath))
            try? FileManager.default.removeItem(atPath: tmpPath)
            try data.write(to: destURL, options: .atomic)
            return fileName
        }

        throw NSError(
            domain: "BlueNap.StartupManagerService",
            code: 2,
            userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("Unable to read configuration file.", comment: "")]
        )
    }

    func unloadAndRemoveOriginalPlist(for item: StartupProgramItem) async throws {
        let target = item.effectiveLaunchctlTarget
        let quotedPath = PowerScheduleService.shellQuote(item.configPath)
        let quotedService = PowerScheduleService.shellQuote("\(target)/\(item.label)")

        let cmd = "/bin/launchctl bootout \(target) \(quotedPath) 2>/dev/null || " +
            "/bin/launchctl bootout \(quotedService) 2>/dev/null || true; " +
            "/bin/launchctl disable \(quotedService) 2>/dev/null || true; " +
            "rm -f \(quotedPath)"

        if item.domain.requiresAdmin {
            try await executeAdminShell(cmd)
        } else {
            _ = LaunchdInspector.runQuickCommand("/bin/sh", arguments: ["-c", cmd])
        }
    }

    func restorePlistFromVault(_ item: StartupProgramItem) async throws {
        guard let vaultName = item.vaultFileName else {
            throw NSError(
                domain: "BlueNap.StartupManagerService",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("Backup plist file not found.", comment: "")]
            )
        }
        let vaultFileURL = filesDir.appendingPathComponent(vaultName)
        let data = try Data(contentsOf: vaultFileURL)

        let target = item.effectiveLaunchctlTarget
        let parentDir = URL(fileURLWithPath: item.configPath).deletingLastPathComponent().path
        let quotedParent = PowerScheduleService.shellQuote(parentDir)
        let quotedDest = PowerScheduleService.shellQuote(item.configPath)
        let quotedService = PowerScheduleService.shellQuote("\(target)/\(item.label)")

        if item.domain.requiresAdmin {
            let tempURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("restore_\(vaultName)")
            try data.write(to: tempURL, options: .atomic)
            let quotedTmp = PowerScheduleService.shellQuote(tempURL.path)
            let cmd = "mkdir -p \(quotedParent) && cp \(quotedTmp) \(quotedDest) && " +
                "chown root:wheel \(quotedDest) && chmod 644 \(quotedDest) && rm -f \(quotedTmp) && " +
                "(/bin/launchctl enable \(quotedService) 2>/dev/null || true) && " +
                "(/bin/launchctl bootstrap \(target) \(quotedDest) 2>/dev/null || true)"
            try await executeAdminShell(cmd)
        } else {
            try FileManager.default.createDirectory(atPath: parentDir, withIntermediateDirectories: true)
            try data.write(to: URL(fileURLWithPath: item.configPath), options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: item.configPath)
            let cmd = "/bin/launchctl enable \(quotedService) 2>/dev/null || true; " +
                "/bin/launchctl bootstrap \(target) \(quotedDest) 2>/dev/null || true"
            _ = LaunchdInspector.runQuickCommand("/bin/sh", arguments: ["-c", cmd])
        }
    }

    func setLaunchctlEnabled(_ enabled: Bool, for item: StartupProgramItem) async throws {
        let target = item.effectiveLaunchctlTarget
        let quotedService = PowerScheduleService.shellQuote("\(target)/\(item.label)")
        let quotedPath = PowerScheduleService.shellQuote(item.configPath)

        let cmd = if enabled {
            "/bin/launchctl enable \(quotedService) 2>/dev/null || true; " +
                (item.configPath.hasSuffix(".plist")
                    ? "/bin/launchctl bootstrap \(target) \(quotedPath) 2>/dev/null || true"
                    : "true")
        } else {
            "/bin/launchctl bootout \(quotedService) 2>/dev/null || true; " +
                "/bin/launchctl disable \(quotedService)"
        }

        if item.requiresAdminForToggle {
            try await executeAdminShell(cmd)
        } else {
            _ = LaunchdInspector.runQuickCommand("/bin/sh", arguments: ["-c", cmd])
        }
    }

    func executeAdminShell(_ command: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try self.runAdminShellSync(command)
                    continuation.resume(returning: ())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    nonisolated func runAdminShellSync(_ command: String) throws {
        let script = PowerScheduleService.appleScriptPrivilegeWrapper(for: command)
        var errorInfo: NSDictionary?
        if let appleScript = NSAppleScript(source: script) {
            _ = appleScript.executeAndReturnError(&errorInfo)
            if let error = errorInfo {
                let msg = error[NSAppleScript.errorMessage] as? String
                    ?? NSLocalizedString("Authorization failed", comment: "")
                throw NSError(domain: "BlueNap.StartupManagerService", code: 1, userInfo: [NSLocalizedDescriptionKey: msg])
            }
        }
    }

    func ensureVaultDirs() throws {
        if !FileManager.default.fileExists(atPath: filesDir.path) {
            try FileManager.default.createDirectory(at: filesDir, withIntermediateDirectories: true)
        }
    }

    func removeVaultFile(named name: String?) {
        guard let name, !name.isEmpty else { return }
        try? FileManager.default.removeItem(at: filesDir.appendingPathComponent(name))
    }

    func loadIndex() -> StartupVaultIndex {
        guard let data = try? Data(contentsOf: indexURL),
              let decoded = try? JSONDecoder().decode(StartupVaultIndex.self, from: data)
        else {
            return StartupVaultIndex()
        }
        return decoded
    }

    func saveIndex(_ index: StartupVaultIndex) throws {
        try ensureVaultDirs()
        let data = try JSONEncoder().encode(index)
        try data.write(to: indexURL, options: .atomic)
    }

    static func sortItems(_ lhs: StartupProgramItem, _ rhs: StartupProgramItem) -> Bool {
        if lhs.isBrokenOrphan != rhs.isBrokenOrphan {
            return lhs.isBrokenOrphan
        }
        if lhs.isEnabled != rhs.isEnabled {
            return lhs.isEnabled
        }
        if (lhs.runningPID != nil) != (rhs.runningPID != nil) {
            return lhs.runningPID != nil
        }
        return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
    }

    static func makeDemoSnapshot(onlyTimed: Bool) -> StartupSnapshot {
        let demoItems: [StartupProgramItem] = [
            StartupProgramItem(
                id: "demo-s1",
                label: "io.github.clash-verge-rev",
                displayName: "Clash Verge",
                domain: .userAgent,
                triggerKind: .runAtLoad,
                configPath: "/Users/demo/Library/LaunchAgents/io.github.clash-verge-rev.plist",
                executablePath: "/Applications/Clash Verge.app/Contents/MacOS/clash-verge",
                programArgumentsSummary: nil,
                hostAppPath: "/Applications/Clash Verge.app",
                executableExists: true,
                runningPID: 845,
                isEnabled: true,
                isTrashed: false,
                isEmbeddedDaemon: false,
                hasTimerTrigger: false,
                scheduleSummary: nil,
                vaultFileName: nil,
                updatedAt: nil
            ),
            StartupProgramItem(
                id: "demo-s2",
                label: "com.google.GoogleUpdater.wake",
                displayName: "GoogleUpdater (wake)",
                domain: .userAgent,
                triggerKind: .timed,
                configPath: "/Users/demo/Library/LaunchAgents/com.google.GoogleUpdater.wake.plist",
                executablePath: "/Users/demo/Library/Application Support/Google/GoogleUpdater/" +
                    "Current/GoogleUpdater.app/Contents/MacOS/GoogleUpdater",
                programArgumentsSummary: nil,
                hostAppPath: nil,
                executableExists: true,
                runningPID: nil,
                isEnabled: true,
                isTrashed: false,
                isEmbeddedDaemon: false,
                hasTimerTrigger: true,
                scheduleSummary: NSLocalizedString("Every 1 hr(s)", comment: ""),
                vaultFileName: nil,
                updatedAt: nil
            )
        ]
        let filtered = onlyTimed ? demoItems.filter(\.hasTimerTrigger) : demoItems
        return StartupSnapshot(items: filtered, trashedItems: [])
    }
}
