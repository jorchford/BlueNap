//
//  LaunchdInspector.swift
//  Bluesnooze
//
//  Created on 2026-12-15.
//

import Darwin
import Foundation

struct LaunchctlRuntimeState: Sendable {
    var runningPIDsByLabel: [String: Int] = [:]
    var guiDisabledMap: [String: Bool] = [:]
    var systemDisabledMap: [String: Bool] = [:]
}

struct LaunchdScanContext: Sendable {
    let runtime: LaunchctlRuntimeState
    let procPaths: [Int: String]
}

enum LaunchdInspector {
    static func captureRuntimeState() -> LaunchctlRuntimeState {
        autoreleasepool {
            let uid = getuid()
            var state = LaunchctlRuntimeState()

            // `launchctl list` is ~8 KB vs `launchctl print gui/<uid>` (~500 KB), avoiding huge heap churn
            let listOut = runQuickCommand("/bin/launchctl", arguments: ["list"])
            parseLaunchctlList(from: listOut, pids: &state.runningPIDsByLabel)

            let guiDisabledOut = runQuickCommand("/bin/launchctl", arguments: ["print-disabled", "gui/\(uid)"])
            parseDisabledOnly(from: guiDisabledOut, into: &state.guiDisabledMap)

            let sysDisabledOut = runQuickCommand("/bin/launchctl", arguments: ["print-disabled", "system"])
            parseDisabledOnly(from: sysDisabledOut, into: &state.systemDisabledMap)

            mergeSystemProcessPIDs(into: &state.runningPIDsByLabel)
            return state
        }
    }

    static func resolveRunningPID(
        label: String,
        executablePath: String?,
        context: LaunchdScanContext
    ) -> Int? {
        if let pid = context.runtime.runningPIDsByLabel[label], pid > 0 {
            return pid
        }
        guard let execPath = executablePath, !execPath.isEmpty else { return nil }
        return context.procPaths.first(where: { $0.value == execPath })?.key
    }

    static func listAllProcessPaths() -> [Int: String] {
        var pids = [pid_t](repeating: 0, count: 4096)
        let bytesUsed = proc_listpids(UInt32(PROC_ALL_PIDS), 0, &pids, Int32(MemoryLayout<pid_t>.stride * pids.count))
        let count = max(0, Int(bytesUsed) / MemoryLayout<pid_t>.stride)
        var map: [Int: String] = [:]
        var pathBuffer = [CChar](repeating: 0, count: 4096)

        for index in 0 ..< count {
            let pid = pids[index]
            guard pid > 0 else { continue }
            let len = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
            if len > 0 {
                let path = pathBuffer.withUnsafeBufferPointer { $0.baseAddress.map { String(cString: $0) } ?? "" }
                if !path.isEmpty {
                    map[Int(pid)] = path
                }
            }
        }
        return map
    }

    // MARK: - Plist & Bundle Scanning

    static func scanAllLiveItems() -> [StartupProgramItem] {
        let items: [StartupProgramItem] = autoreleasepool {
            let context = LaunchdScanContext(runtime: captureRuntimeState(), procPaths: listAllProcessPaths())
            var scanned: [StartupProgramItem] = []

            let userAgentsDir = (NSHomeDirectory() as NSString).appendingPathComponent("Library/LaunchAgents")
            scanned.append(contentsOf: scanPlistDirectory(userAgentsDir, domain: .userAgent, context: context))
            scanned.append(contentsOf: scanPlistDirectory("/Library/LaunchAgents", domain: .systemAgent, context: context))
            scanned.append(contentsOf: scanPlistDirectory("/Library/LaunchDaemons", domain: .systemDaemon, context: context))
            scanned.append(contentsOf: scanEmbeddedAppItems(context: context))
            return scanned
        }
        malloc_zone_pressure_relief(nil, 0)
        return items
    }

    static func scanPlistDirectory(
        _ directoryPath: String,
        domain: LaunchdDomain,
        context: LaunchdScanContext
    ) -> [StartupProgramItem] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directoryPath) else {
            return []
        }
        var results: [StartupProgramItem] = []
        for name in names.sorted() where name.hasSuffix(".plist") {
            let fullPath = (directoryPath as NSString).appendingPathComponent(name)
            if let item = parsePlistFile(
                at: fullPath,
                domain: domain,
                isEmbeddedDaemon: domain == .systemDaemon,
                context: context
            ) {
                results.append(item)
            }
        }
        return results
    }

    static func parsePlistFile(
        at plistPath: String,
        domain: LaunchdDomain,
        isEmbeddedDaemon: Bool,
        context: LaunchdScanContext
    ) -> StartupProgramItem? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: plistPath)),
              let dict = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
        else {
            return nil
        }
        return parsePlistDictionary(
            dict,
            configPath: plistPath,
            domain: domain,
            isEmbeddedDaemon: isEmbeddedDaemon,
            context: context
        )
    }

    static func parsePlistDictionary(
        _ dict: [String: Any],
        configPath: String,
        domain: LaunchdDomain,
        isEmbeddedDaemon: Bool,
        context: LaunchdScanContext
    ) -> StartupProgramItem {
        let fallbackLabel = URL(fileURLWithPath: configPath).deletingPathExtension().lastPathComponent
        let label = (dict["Label"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? fallbackLabel

        let (execPath, argsSummary) = resolveExecutableAndArguments(from: dict, configPath: configPath)
        let hostApp = extractAppBundlePath(from: execPath) ?? extractAppBundlePath(from: configPath)
        let exists = execPath.map { FileManager.default.fileExists(atPath: $0) } ?? true

        let interval = (dict["StartInterval"] as? NSNumber)?.intValue
        let scheduleText = formatScheduleSummary(
            intervalSeconds: interval,
            calendarText: formatCalendarIntervals(dict["StartCalendarInterval"])
        )
        let triggerKind = classifyTriggerKind(from: dict, hasTimer: scheduleText != nil)
        let isEnabled = resolvePlistEnabledState(
            label: label,
            dict: dict,
            useSystemDomain: domain == .systemDaemon || isEmbeddedDaemon,
            runtime: context.runtime
        )
        let pid = isEnabled ? resolveRunningPID(label: label, executablePath: execPath, context: context) : nil
        let friendlyName = makeFriendlyDisplayName(label: label, hostAppPath: hostApp, executablePath: execPath)

        return StartupProgramItem(
            id: "\(domain.rawValue):\(configPath)",
            label: label,
            displayName: friendlyName,
            domain: domain,
            triggerKind: triggerKind,
            configPath: configPath,
            executablePath: execPath,
            programArgumentsSummary: argsSummary,
            hostAppPath: hostApp,
            executableExists: exists,
            runningPID: pid,
            isEnabled: isEnabled,
            isTrashed: false,
            isEmbeddedDaemon: isEmbeddedDaemon,
            hasTimerTrigger: scheduleText != nil,
            scheduleSummary: scheduleText,
            vaultFileName: nil,
            updatedAt: nil
        )
    }

    private static func classifyTriggerKind(from dict: [String: Any], hasTimer: Bool) -> StartupTriggerKind {
        if isKeepAliveConfigured(dict["KeepAlive"]) {
            return .keepAlive
        }
        let runAtLoad = (dict["RunAtLoad"] as? Bool) ?? ((dict["RunAtLoad"] as? NSNumber)?.boolValue) ?? false
        if runAtLoad {
            return .runAtLoad
        }
        return hasTimer ? .timed : .onDemand
    }

    private static func resolvePlistEnabledState(
        label: String,
        dict: [String: Any],
        useSystemDomain: Bool,
        runtime: LaunchctlRuntimeState
    ) -> Bool {
        let plistDisabled = (dict["Disabled"] as? Bool) ?? ((dict["Disabled"] as? NSNumber)?.boolValue) ?? false
        let disabledMap = useSystemDomain ? runtime.systemDisabledMap : runtime.guiDisabledMap
        if let overrideDisabled = disabledMap[label] {
            return !overrideDisabled
        }
        return !plistDisabled
    }

    // MARK: - Embedded App LoginItems & SMAppService Helpers

    private static func scanEmbeddedAppItems(context: LaunchdScanContext) -> [StartupProgramItem] {
        let appRoots = ["/Applications", (NSHomeDirectory() as NSString).appendingPathComponent("Applications")]
        var items: [StartupProgramItem] = []

        for root in appRoots {
            guard let appNames = try? FileManager.default.contentsOfDirectory(atPath: root) else { continue }
            for appName in appNames.sorted() where appName.hasSuffix(".app") {
                let appPath = (root as NSString).appendingPathComponent(appName)
                items.append(contentsOf: inspectAppBundle(at: appPath, context: context))
            }
        }
        return items
    }

    private static func inspectAppBundle(at appPath: String, context: LaunchdScanContext) -> [StartupProgramItem] {
        var found: [StartupProgramItem] = []
        let fm = FileManager.default

        let loginItemsDir = (appPath as NSString).appendingPathComponent("Contents/Library/LoginItems")
        if let helpers = try? fm.contentsOfDirectory(atPath: loginItemsDir) {
            for helper in helpers.sorted() where helper.hasSuffix(".app") {
                let helperPath = (loginItemsDir as NSString).appendingPathComponent(helper)
                if let item = parseLoginItemBundle(at: helperPath, hostAppPath: appPath, context: context) {
                    found.append(item)
                }
            }
        }

        let agentsDir = (appPath as NSString).appendingPathComponent("Contents/Library/LaunchAgents")
        if let plists = try? fm.contentsOfDirectory(atPath: agentsDir) {
            for plist in plists.sorted() where plist.hasSuffix(".plist") {
                let full = (agentsDir as NSString).appendingPathComponent(plist)
                if let item = parsePlistFile(at: full, domain: .appEmbedded, isEmbeddedDaemon: false, context: context) {
                    found.append(item)
                }
            }
        }

        let daemonsDir = (appPath as NSString).appendingPathComponent("Contents/Library/LaunchDaemons")
        if let plists = try? fm.contentsOfDirectory(atPath: daemonsDir) {
            for plist in plists.sorted() where plist.hasSuffix(".plist") {
                let full = (daemonsDir as NSString).appendingPathComponent(plist)
                if let item = parsePlistFile(at: full, domain: .appEmbedded, isEmbeddedDaemon: true, context: context) {
                    found.append(item)
                }
            }
        }

        return found
    }

    private static func parseLoginItemBundle(
        at helperAppPath: String,
        hostAppPath: String,
        context: LaunchdScanContext
    ) -> StartupProgramItem? {
        let infoPlistPath = (helperAppPath as NSString).appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: infoPlistPath)),
              let info = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let bundleID = info["CFBundleIdentifier"] as? String
        else {
            return nil
        }

        let execName = (info["CFBundleExecutable"] as? String)
            ?? URL(fileURLWithPath: helperAppPath).deletingPathExtension().lastPathComponent
        let execPath = (helperAppPath as NSString).appendingPathComponent("Contents/MacOS/\(execName)")
        let exists = FileManager.default.fileExists(atPath: execPath)

        let pid = resolveRunningPID(label: bundleID, executablePath: execPath, context: context)
        let isExplicitlyDisabled = context.runtime.guiDisabledMap[bundleID] == true
        let isRegisteredEnabled = context.runtime.guiDisabledMap[bundleID] == false
        let isEnabled = !isExplicitlyDisabled && (isRegisteredEnabled || pid != nil)

        let hostName = URL(fileURLWithPath: hostAppPath).deletingPathExtension().lastPathComponent
        let helperName = URL(fileURLWithPath: helperAppPath).deletingPathExtension().lastPathComponent
        let title = helperName.localizedCaseInsensitiveContains(hostName) ? helperName : "\(hostName) (\(helperName))"

        return StartupProgramItem(
            id: "embedded:\(helperAppPath)",
            label: bundleID,
            displayName: title,
            domain: .appEmbedded,
            triggerKind: .loginItemApp,
            configPath: helperAppPath,
            executablePath: execPath,
            programArgumentsSummary: nil,
            hostAppPath: hostAppPath,
            executableExists: exists,
            runningPID: pid,
            isEnabled: isEnabled,
            isTrashed: false,
            isEmbeddedDaemon: false,
            hasTimerTrigger: false,
            scheduleSummary: nil,
            vaultFileName: nil,
            updatedAt: nil
        )
    }
}
