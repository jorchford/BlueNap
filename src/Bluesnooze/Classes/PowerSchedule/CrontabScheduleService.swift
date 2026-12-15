//
//  CrontabScheduleService.swift
//  Bluesnooze
//
//  Created on 2026-12-15.
//

import Foundation

struct CrontabScheduleItem: Identifiable, Codable, Equatable, Sendable {
    var id: String
    var lineIndex: Int?
    var expression: String
    var command: String
    var scriptPath: String?
    var scriptExists: Bool
    var sourcePath: String
    var isSystemReadOnly: Bool
    var isEnabled: Bool
    var isTrashed: Bool
    var updatedAt: Date?

    var humanScheduleSummary: String {
        Self.describeCronExpression(expression)
    }

    static func describeCronExpression(_ expr: String) -> String {
        let clean = expr.trimmingCharacters(in: .whitespaces)
        if let shorthand = describeShorthandCron(clean) {
            return shorthand
        }

        let parts = clean.split(whereSeparator: \.isWhitespace).map(String.init)
        guard parts.count == 5 else { return clean }
        let (minField, hourField, dom, mon, dow) = (parts[0], parts[1], parts[2], parts[3], parts[4])

        if minField.hasPrefix("*/"), let step = Int(minField.dropFirst(2)),
           hourField == "*", dom == "*", mon == "*", dow == "*" {
            return "\(String(format: NSLocalizedString("Every %d min(s)", comment: ""), step)) (\(clean))"
        }
        if minField == "0", hourField.hasPrefix("*/"), let step = Int(hourField.dropFirst(2)),
           dom == "*", mon == "*", dow == "*" {
            return "\(String(format: NSLocalizedString("Every %d hr(s)", comment: ""), step)) (\(clean))"
        }
        if let minute = Int(minField), let hour = Int(hourField), dom == "*", mon == "*" {
            let timeStr = String(format: "%02d:%02d", hour, minute)
            if dow == "*" {
                return "\(NSLocalizedString("Every Day", comment: "")) \(timeStr) (\(clean))"
            }
            if dow == "1-5" {
                return "\(NSLocalizedString("Weekdays", comment: "")) \(timeStr) (\(clean))"
            }
        }
        return clean
    }

    private static func describeShorthandCron(_ clean: String) -> String? {
        switch clean.lowercased() {
        case "@reboot":
            "\(NSLocalizedString("At Reboot", comment: "")) (@reboot)"
        case "@hourly":
            "\(String(format: NSLocalizedString("Every %d hr(s)", comment: ""), 1)) (@hourly)"
        case "@daily", "@midnight":
            "\(NSLocalizedString("Every Day", comment: "")) 00:00 (\(clean))"
        case "@weekly":
            "\(NSLocalizedString("Sun", comment: "")) 00:00 (@weekly)"
        case "@monthly":
            "\(String(format: NSLocalizedString("Day %d %@", comment: ""), 1, "00:00")) (@monthly)"
        default:
            nil
        }
    }
}

struct CrontabSnapshot: Sendable {
    var items: [CrontabScheduleItem] = []
    var trashedItems: [CrontabScheduleItem] = []
}

/// Manages user `crontab` scheduled tasks with inline `# [BlueNap-Disabled]` pause and backup trash.
actor CrontabScheduleService {
    static let shared = CrontabScheduleService()

    static let disabledPrefix = "# [BlueNap-Disabled] "
    private let trashURL: URL

    init(customTrashURL: URL? = nil) {
        if let customTrashURL {
            trashURL = customTrashURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
            trashURL = appSupport
                .appendingPathComponent("BlueNap", isDirectory: true)
                .appendingPathComponent("crontab-trash.json")
        }
    }

    func loadSnapshot() -> CrontabSnapshot {
        if CommandLine.arguments.contains("--demo") {
            let sample = CrontabScheduleItem(
                id: "cron-demo-1",
                lineIndex: 0,
                expression: "0 3 * * *",
                command: "/usr/local/bin/backup-dotfiles.sh --quiet",
                scriptPath: "/usr/local/bin/backup-dotfiles.sh",
                scriptExists: true,
                sourcePath: NSLocalizedString("User crontab", comment: ""),
                isSystemReadOnly: false,
                isEnabled: true,
                isTrashed: false,
                updatedAt: nil
            )
            return CrontabSnapshot(items: [sample], trashedItems: [])
        }

        let userLines = readUserCrontabLines()
        var items: [CrontabScheduleItem] = []
        let userSourceLabel = NSLocalizedString("User crontab", comment: "")

        for (idx, line) in userLines.enumerated() {
            if let parsed = Self.parseCrontabLine(line, lineIndex: idx, sourcePath: userSourceLabel, isSystem: false) {
                items.append(parsed)
            }
        }

        // Also inspect `/etc/crontab` if present so hidden system cron jobs are surfaced
        if let sysText = try? String(contentsOfFile: "/etc/crontab", encoding: .utf8) {
            for (idx, line) in sysText.components(separatedBy: .newlines).enumerated() {
                if let parsed = Self.parseCrontabLine(line, lineIndex: idx, sourcePath: "/etc/crontab", isSystem: true) {
                    items.append(parsed)
                }
            }
        }

        let trash = loadTrash().sorted { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }
        return CrontabSnapshot(items: items, trashedItems: trash)
    }

    func setEnabled(_ enabled: Bool, for item: CrontabScheduleItem) throws -> (snapshot: CrontabSnapshot, message: String) {
        guard !item.isSystemReadOnly, let idx = item.lineIndex else {
            return (loadSnapshot(), NSLocalizedString("System /etc/crontab entries are read-only.", comment: ""))
        }

        var lines = readUserCrontabLines()
        guard idx >= 0, idx < lines.count else {
            return (loadSnapshot(), NSLocalizedString("Crontab changed externally; refreshed list.", comment: ""))
        }

        let rawLine = "\(item.expression) \(item.command)"
        lines[idx] = enabled ? rawLine : "\(Self.disabledPrefix)\(rawLine)"
        try writeUserCrontabLines(lines)

        let msg = enabled
            ? NSLocalizedString("Crontab job restored and enabled.", comment: "")
            : NSLocalizedString("Crontab job turned off (commented in crontab).", comment: "")
        return (loadSnapshot(), msg)
    }

    func moveToTrash(_ item: CrontabScheduleItem) throws -> (snapshot: CrontabSnapshot, message: String) {
        guard !item.isSystemReadOnly, let idx = item.lineIndex else {
            return (loadSnapshot(), NSLocalizedString("System /etc/crontab entries are read-only.", comment: ""))
        }

        var lines = readUserCrontabLines()
        if idx >= 0, idx < lines.count {
            lines.remove(at: idx)
            try writeUserCrontabLines(lines)
        }

        var trash = loadTrash()
        var trashed = item
        trashed.id = "crontrash:\(UUID().uuidString)"
        trashed.lineIndex = nil
        trashed.isEnabled = false
        trashed.isTrashed = true
        trashed.updatedAt = Date()
        trash.insert(trashed, at: 0)
        try saveTrash(trash)

        return (
            loadSnapshot(),
            NSLocalizedString("Moved to backup trash. Click Restore anytime to bring it back.", comment: "")
        )
    }

    func restoreFromTrash(_ item: CrontabScheduleItem) throws -> (snapshot: CrontabSnapshot, message: String) {
        var lines = readUserCrontabLines()
        while lines.last?.isEmpty == true {
            lines.removeLast()
        }
        lines.append("\(item.expression) \(item.command)")
        try writeUserCrontabLines(lines)

        var trash = loadTrash()
        trash.removeAll { $0.id == item.id }
        try saveTrash(trash)

        return (loadSnapshot(), NSLocalizedString("Crontab job restored.", comment: ""))
    }

    func deletePermanently(_ item: CrontabScheduleItem) throws -> (snapshot: CrontabSnapshot, message: String) {
        var trash = loadTrash()
        trash.removeAll { $0.id == item.id }
        try saveTrash(trash)
        return (loadSnapshot(), NSLocalizedString("Permanently removed from backup trash.", comment: ""))
    }

    func emptyTrash() throws -> (snapshot: CrontabSnapshot, message: String) {
        try saveTrash([])
        return (loadSnapshot(), NSLocalizedString("Backup trash emptied.", comment: ""))
    }

    func addEntry(expression: String, command: String) throws -> (snapshot: CrontabSnapshot, message: String) {
        let cleanExpr = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanCmd = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanExpr.isEmpty, !cleanCmd.isEmpty else {
            throw NSError(
                domain: "BlueNap.Crontab",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("Cron expression and command cannot be empty.", comment: "")]
            )
        }

        var lines = readUserCrontabLines()
        while lines.last?.isEmpty == true {
            lines.removeLast()
        }
        lines.append("\(cleanExpr) \(cleanCmd)")
        try writeUserCrontabLines(lines)
        return (loadSnapshot(), NSLocalizedString("New crontab job added.", comment: ""))
    }

    // MARK: - Parsing & Crontab CLI I/O

    static func parseCrontabLine(
        _ rawLine: String,
        lineIndex: Int,
        sourcePath: String,
        isSystem: Bool
    ) -> CrontabScheduleItem? {
        let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }

        var isEnabled = true
        var body = trimmed

        if trimmed.hasPrefix(disabledPrefix) {
            isEnabled = false
            body = String(trimmed.dropFirst(disabledPrefix.count)).trimmingCharacters(in: .whitespaces)
        } else if trimmed.hasPrefix("#") {
            return nil
        }

        // Skip environment variable assignments like `PATH=/usr/bin:/bin` or `SHELL=/bin/zsh`
        if let firstToken = body.split(whereSeparator: \.isWhitespace).first,
           firstToken.contains("="), !firstToken.hasPrefix("@"), !firstToken.hasPrefix("*") {
            return nil
        }

        let parsed: (expr: String, cmd: String)? = if body.hasPrefix("@") {
            splitSpecialCron(body, isSystem: isSystem)
        } else {
            splitFiveFieldCron(body, isSystem: isSystem)
        }

        guard let (expr, cmd) = parsed, !cmd.isEmpty else { return nil }
        let scriptPath = LaunchdInspector.extractScriptPath(from: cmd.components(separatedBy: .whitespaces))
        let scriptExists = scriptPath.map { FileManager.default.fileExists(atPath: $0) } ?? true

        return CrontabScheduleItem(
            id: "\(sourcePath):\(lineIndex):\(expr):\(cmd)",
            lineIndex: lineIndex,
            expression: expr,
            command: cmd,
            scriptPath: scriptPath,
            scriptExists: scriptExists,
            sourcePath: sourcePath,
            isSystemReadOnly: isSystem,
            isEnabled: isEnabled,
            isTrashed: false,
            updatedAt: nil
        )
    }

    private static func splitSpecialCron(_ body: String, isSystem: Bool) -> (String, String)? {
        let tokens = body.split(maxSplits: isSystem ? 2 : 1, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
        if isSystem, tokens.count >= 3 {
            return (String(tokens[0]), String(tokens[2]))
        }
        if !isSystem, tokens.count >= 2 {
            return (String(tokens[0]), String(tokens[1]))
        }
        return nil
    }

    private static func splitFiveFieldCron(_ body: String, isSystem: Bool) -> (String, String)? {
        let neededSplits = isSystem ? 6 : 5
        let tokens = body.split(maxSplits: neededSplits, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
        guard tokens.count > neededSplits else { return nil }
        let expr = tokens.prefix(5).joined(separator: " ")
        let cmd = String(tokens[neededSplits])
        return (expr, cmd)
    }

    private func readUserCrontabLines() -> [String] {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/crontab")
        proc.arguments = ["-l"]
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = Pipe()
        do {
            try proc.run()
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0,
                  let text = String(data: data, encoding: .utf8)
            else {
                return []
            }
            var lines = text.components(separatedBy: .newlines)
            if lines.last == "" {
                lines.removeLast()
            }
            return lines
        } catch {
            return []
        }
    }

    private func writeUserCrontabLines(_ lines: [String]) throws {
        let nonEmpty = lines.contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        if !nonEmpty {
            _ = LaunchdInspector.runQuickCommand("/usr/bin/crontab", arguments: ["-r"])
            return
        }

        let tmpURL = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("bluenap_crontab_\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: tmpURL) }

        let content = lines.joined(separator: "\n") + "\n"
        try content.write(to: tmpURL, atomically: true, encoding: .utf8)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/crontab")
        proc.arguments = [tmpURL.path]
        let errPipe = Pipe()
        proc.standardError = errPipe
        try proc.run()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()

        if proc.terminationStatus != 0 {
            let errMsg = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
                ?? NSLocalizedString("Failed to update crontab.", comment: "")
            throw NSError(domain: "BlueNap.Crontab", code: 1, userInfo: [NSLocalizedDescriptionKey: errMsg])
        }
    }

    private func loadTrash() -> [CrontabScheduleItem] {
        guard let data = try? Data(contentsOf: trashURL),
              let decoded = try? JSONDecoder().decode([CrontabScheduleItem].self, from: data)
        else {
            return []
        }
        return decoded
    }

    private func saveTrash(_ items: [CrontabScheduleItem]) throws {
        let dir = trashURL.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let data = try JSONEncoder().encode(items)
        try data.write(to: trashURL, options: .atomic)
    }
}
