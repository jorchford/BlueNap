//
//  WakeGuardService.swift
//  Bluesnooze
//
//  Created on 2026-12-16.
//

import Cocoa
import Foundation

struct InterceptedWakeRecord: Identifiable, Equatable, Sendable {
    let id: String
    let timestamp: String
    let rawLine: String
    let friendlyTitle: String
    let explanation: String
}

struct WakeGuardStatus: Sendable {
    var isGuardEnabled = false
    var cancelRepeating = false
    var powerNapEnabled: Bool?
    var wompEnabled: Bool?
    var interceptedCount = 0
}

/// Manages a native root LaunchDaemon (`com.needai.bluenap.wakeguard`) that automatically intercepts and cancels
/// macOS scheduled power events (`pmset schedule cancelall`) without modifying `/etc/sudoers`.
actor WakeGuardService {
    static let shared = WakeGuardService()

    static let daemonLabel = "com.needai.bluenap.wakeguard"
    static let plistPath = "/Library/LaunchDaemons/com.needai.bluenap.wakeguard.plist"
    static let scriptPath = "/usr/local/libexec/bluenap/bluenap-wakeguard.sh"
    static let logPath = "/Library/Logs/BlueNapWakeGuard.log"
    static let autoWakePath = "/Library/Preferences/SystemConfiguration/com.apple.AutoWake.plist"

    func loadStatus() -> WakeGuardStatus {
        let isInstalled = FileManager.default.fileExists(atPath: Self.plistPath)
        var cancelRepeat = false
        if isInstalled, let scriptText = try? String(contentsOfFile: Self.scriptPath, encoding: .utf8) {
            cancelRepeat = scriptText.contains("CANCEL_REPEATING=1")
        }

        let (powerNap, womp) = readPowerNapAndWompState()
        let logs = Self.readInterceptedRecords()

        return WakeGuardStatus(
            isGuardEnabled: isInstalled,
            cancelRepeating: cancelRepeat,
            powerNapEnabled: powerNap,
            wompEnabled: womp,
            interceptedCount: logs.count
        )
    }

    func enableGuard(cancelRepeating: Bool) async throws -> (status: WakeGuardStatus, message: String) {
        // Back up any currently active pmset schedules into BlueNap's Backup Trash before clearing
        let currentPower = await PowerScheduleService.shared.loadSnapshot()
        let activeToBackup = currentPower.activeAndDisabledItems.filter {
            $0.state == .active && (cancelRepeating || !$0.trigger.isRepeating)
        }

        let scriptContent = Self.generateGuardScript(cancelRepeating: cancelRepeating)
        let plistContent = Self.generateDaemonPlist()

        let tmpScript = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("bluenap_wakeguard_\(UUID().uuidString).sh")
        let tmpPlist = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("bluenap_wakeguard_\(UUID().uuidString).plist")
        try scriptContent.write(to: tmpScript, atomically: true, encoding: .utf8)
        try plistContent.write(to: tmpPlist, atomically: true, encoding: .utf8)

        let qTmpScript = PowerScheduleService.shellQuote(tmpScript.path)
        let qTmpPlist = PowerScheduleService.shellQuote(tmpPlist.path)
        let qScript = PowerScheduleService.shellQuote(Self.scriptPath)
        let qPlist = PowerScheduleService.shellQuote(Self.plistPath)

        var cmd = "mkdir -p /usr/local/libexec/bluenap /Library/LaunchDaemons /Library/Logs && " +
            "cp \(qTmpScript) \(qScript) && chown root:wheel \(qScript) && chmod 755 \(qScript) && " +
            "cp \(qTmpPlist) \(qPlist) && chown root:wheel \(qPlist) && chmod 644 \(qPlist) && " +
            "rm -f \(qTmpScript) \(qTmpPlist) && " +
            "/usr/bin/pmset schedule cancelall"
        if cancelRepeating {
            cmd += " && /usr/bin/pmset repeat cancel"
        }
        cmd += " && (/bin/launchctl bootout system \(qPlist) 2>/dev/null || true) && " +
            "/bin/launchctl bootstrap system \(qPlist)"

        try await executeAdminShell(cmd)

        if !activeToBackup.isEmpty {
            _ = try? await PowerScheduleService.shared.recordExternallyClearedToTrash(activeToBackup)
        }

        return (
            loadStatus(),
            NSLocalizedString("Auto-wake guard enabled. All hidden scheduled wakes will be blocked automatically.", comment: "")
        )
    }

    func disableGuard() async throws -> (status: WakeGuardStatus, message: String) {
        let qPlist = PowerScheduleService.shellQuote(Self.plistPath)
        let qScript = PowerScheduleService.shellQuote(Self.scriptPath)
        let cmd = "(/bin/launchctl bootout system \(qPlist) 2>/dev/null || true) && " +
            "rm -f \(qPlist) \(qScript)"
        try await executeAdminShell(cmd)
        return (
            loadStatus(),
            NSLocalizedString("Auto-wake guard turned off.", comment: "")
        )
    }

    func cancelAllSchedulesNow(includeRepeating: Bool) async throws -> (status: WakeGuardStatus, message: String) {
        let currentPower = await PowerScheduleService.shared.loadSnapshot()
        let activeTargets = currentPower.activeAndDisabledItems.filter {
            $0.state == .active && (includeRepeating || !$0.trigger.isRepeating)
        }

        var cmd = "/usr/bin/pmset schedule cancelall"
        if includeRepeating {
            cmd += " && /usr/bin/pmset repeat cancel"
        }
        try await executeAdminShell(cmd)

        if !activeTargets.isEmpty {
            _ = try? await PowerScheduleService.shared.recordExternallyClearedToTrash(activeTargets)
        }

        return (
            loadStatus(),
            NSLocalizedString("All scheduled power events cleared and backed up to trash.", comment: "")
        )
    }

    func setPowerNapAndWomp(enabled: Bool) async throws -> (status: WakeGuardStatus, message: String) {
        let val = enabled ? "1" : "0"
        let cmd = "/usr/bin/pmset -a powernap \(val) womp \(val)"
        try await executeAdminShell(cmd)
        let msg = enabled
            ? NSLocalizedString("Restored Power Nap and Wake for Network Access.", comment: "")
            : NSLocalizedString("Disabled Power Nap and Wake for Network Access.", comment: "")
        return (loadStatus(), msg)
    }

    func clearInterceptedLog() async throws -> WakeGuardStatus {
        let qLog = PowerScheduleService.shellQuote(Self.logPath)
        try await executeAdminShell("rm -f \(qLog)")
        return loadStatus()
    }

    // MARK: - Helpers & Script Templates

    static func readInterceptedRecords() -> [InterceptedWakeRecord] {
        guard let content = try? String(contentsOfFile: logPath, encoding: .utf8) else {
            return []
        }
        var records: [InterceptedWakeRecord] = []
        let lines = content.components(separatedBy: .newlines).reversed()
        for (idx, raw) in lines.enumerated() {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, trimmed.hasPrefix("["),
                  let closeBracket = trimmed.firstIndex(of: "]")
            else {
                continue
            }
            let ts = String(trimmed[trimmed.index(after: trimmed.startIndex) ..< closeBracket])
            let body = String(trimmed[trimmed.index(after: closeBracket)...]).trimmingCharacters(in: .whitespaces)
            let explained = WakeReasonAnalyzer.explainIdentifier(body)
            records.append(InterceptedWakeRecord(
                id: "guard:\(idx):\(ts)",
                timestamp: ts,
                rawLine: body,
                friendlyTitle: explained.title,
                explanation: explained.detail
            ))
            if records.count >= 40 {
                break
            }
        }
        return records
    }

    private func readPowerNapAndWompState() -> (powerNap: Bool?, womp: Bool?) {
        let out = LaunchdInspector.runQuickCommand("/usr/bin/pmset", arguments: ["-g", "custom"])
        var powerNapOn = false
        var wompOn = false
        var sawPowerNap = false
        var sawWomp = false

        for rawLine in out.components(separatedBy: .newlines) {
            let parts = rawLine.split(whereSeparator: \.isWhitespace)
            guard parts.count >= 2 else { continue }
            if parts[0] == "powernap" {
                sawPowerNap = true
                if parts[1] == "1" {
                    powerNapOn = true
                }
            } else if parts[0] == "womp" {
                sawWomp = true
                if parts[1] == "1" {
                    wompOn = true
                }
            }
        }
        return (sawPowerNap ? powerNapOn : nil, sawWomp ? wompOn : nil)
    }

    static func generateGuardScript(cancelRepeating: Bool) -> String {
        let flag = cancelRepeating ? "1" : "0"
        return """
        #!/bin/sh
        CANCEL_REPEATING=\(flag)
        LOG_FILE="\(Self.logPath)"
        SCHED_OUT="$(/usr/bin/pmset -g sched 2>/dev/null)"
        HAS_ONE_TIME=0
        HAS_REPEAT=0
        printf '%s\\n' "$SCHED_OUT" | /usr/bin/grep -q "Scheduled power events:" && HAS_ONE_TIME=1
        printf '%s\\n' "$SCHED_OUT" | /usr/bin/grep -q "Repeating power events:" && HAS_REPEAT=1
        if [ "$HAS_ONE_TIME" -eq 0 ] && { [ "$CANCEL_REPEATING" -eq 0 ] || [ "$HAS_REPEAT" -eq 0 ]; }; then
          exit 0
        fi
        NOW="$(/bin/date '+%Y-%m-%d %H:%M:%S')"
        printf '%s\\n' "$SCHED_OUT" | /usr/bin/grep -E "at [0-9]|by '" | while IFS= read -r line; do
          printf '[%s] %s\\n' "$NOW" "$line" >> "$LOG_FILE"
        done
        if [ -f "$LOG_FILE" ]; then
          /usr/bin/tail -n 150 "$LOG_FILE" > "${LOG_FILE}.tmp" && /bin/mv -f "${LOG_FILE}.tmp" "$LOG_FILE"
          /bin/chmod 644 "$LOG_FILE"
        fi
        if [ "$HAS_ONE_TIME" -eq 1 ]; then
          /usr/bin/pmset schedule cancelall >/dev/null 2>&1 || true
        fi
        if [ "$CANCEL_REPEATING" -eq 1 ] && [ "$HAS_REPEAT" -eq 1 ]; then
          /usr/bin/pmset repeat cancel >/dev/null 2>&1 || true
        fi
        """
    }

    static func generateDaemonPlist() -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key>
            <string>\(daemonLabel)</string>
            <key>ProgramArguments</key>
            <array>
                <string>\(scriptPath)</string>
            </array>
            <key>WatchPaths</key>
            <array>
                <string>\(autoWakePath)</string>
            </array>
            <key>StartInterval</key>
            <integer>1800</integer>
            <key>ThrottleInterval</key>
            <integer>15</integer>
            <key>RunAtLoad</key>
            <true/>
            <key>ProcessType</key>
            <string>Background</string>
        </dict>
        </plist>
        """
    }

    private func executeAdminShell(_ command: String) async throws {
        let script = PowerScheduleService.appleScriptPrivilegeWrapper(for: command)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                var errorInfo: NSDictionary?
                if let appleScript = NSAppleScript(source: script) {
                    _ = appleScript.executeAndReturnError(&errorInfo)
                    if let error = errorInfo {
                        let msg = error[NSAppleScript.errorMessage] as? String
                            ?? NSLocalizedString("Authorization failed", comment: "")
                        continuation.resume(
                            throwing: NSError(
                                domain: "BlueNap.WakeGuardService",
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
}
