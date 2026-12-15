//
//  LaunchdInspector+Parsing.swift
//  Bluesnooze
//
//  Created on 2026-12-15.
//

import Darwin
import Foundation

extension LaunchdInspector {
    private static let interpreterNames: Set<String> = [
        "sh", "bash", "zsh", "env", "python", "python3", "node", "ruby", "perl", "osascript", "swift"
    ]

    static func resolveExecutableAndArguments(
        from dict: [String: Any],
        configPath: String
    ) -> (executable: String?, summary: String?) {
        let program = (dict["Program"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawArgs = (dict["ProgramArguments"] as? [String]) ?? []
        let argsSummary = rawArgs.isEmpty ? program : rawArgs.joined(separator: " ")

        if let program, !program.isEmpty {
            let baseName = URL(fileURLWithPath: program).lastPathComponent.lowercased()
            if interpreterNames.contains(baseName), let scriptTarget = extractScriptPath(from: Array(rawArgs.dropFirst())) {
                return (scriptTarget, argsSummary)
            }
            return (FileRevealHelper.expandPath(program), argsSummary)
        }

        guard let first = rawArgs.first?.trimmingCharacters(in: .whitespacesAndNewlines), !first.isEmpty else {
            return (nil, nil)
        }

        let baseName = URL(fileURLWithPath: first).lastPathComponent.lowercased()
        if interpreterNames.contains(baseName), let scriptTarget = extractScriptPath(from: Array(rawArgs.dropFirst())) {
            return (scriptTarget, argsSummary)
        }

        let expandedFirst = FileRevealHelper.expandPath(first)
        if expandedFirst.hasPrefix("/") {
            return (expandedFirst, argsSummary)
        }
        let relativeResolved = (URL(fileURLWithPath: configPath).deletingLastPathComponent().path as NSString)
            .appendingPathComponent(expandedFirst)
        if FileManager.default.fileExists(atPath: relativeResolved) {
            return (relativeResolved, argsSummary)
        }
        return (expandedFirst, argsSummary)
    }

    static func extractScriptPath(from arguments: [String]) -> String? {
        for arg in arguments {
            let trimmed = arg.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("-") {
                continue
            }
            for token in trimmed.components(separatedBy: .whitespaces) {
                let clean = token.trimmingCharacters(in: CharacterSet(charactersIn: "'\"`;"))
                if clean.hasPrefix("/") || clean.hasPrefix("~/"), clean != "/dev/null" {
                    let expanded = FileRevealHelper.expandPath(clean)
                    let base = URL(fileURLWithPath: expanded).lastPathComponent.lowercased()
                    if !interpreterNames.contains(base) {
                        return expanded
                    }
                }
            }
        }
        return nil
    }

    static func extractAppBundlePath(from path: String?) -> String? {
        guard let path, let range = path.range(of: ".app/", options: .caseInsensitive) else {
            if let path, path.lowercased().hasSuffix(".app") {
                return path
            }
            return nil
        }
        let endIndex = path.index(range.lowerBound, offsetBy: 4)
        return String(path[..<endIndex])
    }

    static func isKeepAliveConfigured(_ raw: Any?) -> Bool {
        if let flag = raw as? Bool {
            return flag
        }
        if let num = raw as? NSNumber {
            return num.boolValue
        }
        if let dict = raw as? [String: Any], !dict.isEmpty {
            return true
        }
        return false
    }

    static func formatScheduleSummary(intervalSeconds: Int?, calendarText: String?) -> String? {
        var parts: [String] = []
        if let sec = intervalSeconds, sec > 0 {
            if sec % 86400 == 0 {
                parts.append(String(format: NSLocalizedString("Every %d day(s)", comment: ""), sec / 86400))
            } else if sec % 3600 == 0 {
                parts.append(String(format: NSLocalizedString("Every %d hr(s)", comment: ""), sec / 3600))
            } else if sec % 60 == 0 {
                parts.append(String(format: NSLocalizedString("Every %d min(s)", comment: ""), sec / 60))
            } else {
                parts.append(String(format: NSLocalizedString("Every %d sec(s)", comment: ""), sec))
            }
        }
        if let cal = calendarText, !cal.isEmpty {
            parts.append(cal)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func formatCalendarIntervals(_ raw: Any?) -> String? {
        let dicts: [[String: Any]] = if let single = raw as? [String: Any] {
            [single]
        } else if let list = raw as? [[String: Any]] {
            list
        } else {
            []
        }
        guard !dicts.isEmpty else { return nil }

        let formatted = dicts.prefix(3).map { entry -> String in
            let month = (entry["Month"] as? NSNumber)?.intValue
            let day = (entry["Day"] as? NSNumber)?.intValue
            let weekday = (entry["Weekday"] as? NSNumber)?.intValue
            let hour = (entry["Hour"] as? NSNumber)?.intValue
            let minute = (entry["Minute"] as? NSNumber)?.intValue ?? 0

            let timePart = hour.map { String(format: "%02d:%02d", $0, minute) }
                ?? String(format: NSLocalizedString("Minute :%02d", comment: ""), minute)

            if let month, let day {
                return "\(month)/\(day) \(timePart)"
            }
            if let day {
                return String(format: NSLocalizedString("Day %d %@", comment: ""), day, timePart)
            }
            if let weekday, weekday >= 0 {
                let dayKeys = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
                let dayKey = dayKeys[weekday % 7]
                return "\(NSLocalizedString(dayKey, comment: "")) \(timePart)"
            }
            return "\(NSLocalizedString("Every Day", comment: "")) \(timePart)"
        }

        let suffix = dicts.count > 3 ? " (+\(dicts.count - 3))" : ""
        return formatted.joined(separator: ", ") + suffix
    }

    static func makeFriendlyDisplayName(label: String, hostAppPath: String?, executablePath: String?) -> String {
        if let hostAppPath {
            let appName = URL(fileURLWithPath: hostAppPath).deletingPathExtension().lastPathComponent
            let shortLabel = label.components(separatedBy: ".").last ?? label
            if appName.localizedCaseInsensitiveContains(shortLabel) || shortLabel.count <= 3 {
                return appName
            }
            return "\(appName) (\(shortLabel))"
        }
        if let executablePath {
            let execName = URL(fileURLWithPath: executablePath).lastPathComponent
            if !execName.isEmpty, !interpreterNames.contains(execName.lowercased()) {
                return execName
            }
        }
        let parts = label.components(separatedBy: ".").filter {
            !["com", "org", "io", "net", "me", "dev", "app", "github", "macos"].contains($0.lowercased())
        }
        return parts.isEmpty ? label : parts.joined(separator: " · ")
    }

    static func parseLaunchctlList(from output: String, pids: inout [String: Int]) {
        for rawLine in output.components(separatedBy: .newlines) {
            let tokens = rawLine.split(maxSplits: 2, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
            if tokens.count == 3, let pid = Int(tokens[0]), pid > 0 {
                pids[String(tokens[2])] = pid
            }
        }
    }

    static func parseDisabledOnly(from output: String, into disabled: inout [String: Bool]) {
        for rawLine in output.components(separatedBy: .newlines) {
            parseDisabledLine(rawLine.trimmingCharacters(in: .whitespaces), into: &disabled)
        }
    }

    private static func parseDisabledLine(_ line: String, into disabled: inout [String: Bool]) {
        guard line.hasPrefix("\""), let sepRange = line.range(of: "\" => ") else { return }
        let keyStart = line.index(after: line.startIndex)
        let label = String(line[keyStart ..< sepRange.lowerBound])
        let status = String(line[sepRange.upperBound...]).trimmingCharacters(in: .whitespaces)
        if status == "disabled" {
            disabled[label] = true
        } else if status == "enabled" {
            disabled[label] = false
        }
    }

    static func mergeSystemProcessPIDs(into pidsByLabel: inout [String: Int]) {
        var pids = [pid_t](repeating: 0, count: 4096)
        let bytesUsed = proc_listpids(UInt32(PROC_ALL_PIDS), 0, &pids, Int32(MemoryLayout<pid_t>.stride * pids.count))
        let count = max(0, Int(bytesUsed) / MemoryLayout<pid_t>.stride)
        var nameBuf = [CChar](repeating: 0, count: 1024)

        for index in 0 ..< count {
            let pid = pids[index]
            guard pid > 0 else { continue }
            let nameLen = Int(proc_name(pid, &nameBuf, UInt32(nameBuf.count)))
            if nameLen > 0 {
                let name = nameBuf.withUnsafeBufferPointer { $0.baseAddress.map { String(cString: $0) } ?? "" }
                if !name.isEmpty, pidsByLabel[name] == nil {
                    pidsByLabel[name] = Int(pid)
                }
            }
        }
    }

    static func runQuickCommand(_ executable: String, arguments: [String]) -> String {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = Pipe()
        do {
            try proc.run()
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            return String(data: data, encoding: .utf8) ?? ""
        } catch {
            return ""
        }
    }
}
