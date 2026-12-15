//
//  WakeReasonAnalyzer.swift
//  Bluesnooze
//
//  Created on 2026-12-16.
//

import Darwin
import Foundation

struct WakeReasonEvent: Identifiable, Equatable, Sendable {
    let id: String
    let timestamp: String
    let kindLabel: String
    let isDarkWake: Bool
    let durationText: String?
    let batteryText: String?
    let hardwareTrigger: String
    let culpritProcess: String?
    let culpritTitle: String
    let explanation: String
    let rawDetail: String
}

struct WakeReasonSummaryItem: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let count: Int
}

struct WakeReasonReport: Sendable {
    var events: [WakeReasonEvent] = []
    var topCulprits: [WakeReasonSummaryItem] = []
    var interceptedRecords: [InterceptedWakeRecord] = []
}

enum WakeReasonAnalyzer {
    private struct PendingWakeRequest {
        let process: String
        let requestType: String
        let info: String
    }

    private struct ReasonRule {
        let keywords: [String]
        let titleKey: String
        let detailKey: String
    }

    private static let rules: [ReasonRule] = [
        ReasonRule(
            keywords: ["osanalytics", "hardhighengagementtimer"],
            titleKey: "Apple Analytics & Telemetry Wake",
            detailKey: "System usage analytics timer (user-invisible). Turn off Analytics & Improvements in System Settings -> Privacy."
        ),
        ReasonRule(
            keywords: ["calaccessd", "travelengine"],
            titleKey: "Calendar Travel-Time Refresh Wake",
            detailKey: "Calendar periodically wakes the Mac in background to recalculate travel duration for upcoming events."
        ),
        ReasonRule(
            keywords: ["mobileaccessoryupdater", "deviceidlecheck"],
            titleKey: "Accessory Firmware Idle Check (dasd)",
            detailKey: "Background daemon wakes sleeping Mac periodically to check Bluetooth/accessory firmware updates."
        ),
        ReasonRule(
            keywords: ["cspnevaluation"],
            titleKey: "Power Nap / Smart Power Evaluation",
            detailKey: "powerd wakes periodically during sleep to evaluate Power Nap and battery maintenance tasks."
        ),
        ReasonRule(
            keywords: ["tcpkaturnoff"],
            titleKey: "TCP KeepAlive Sleep Timer",
            detailKey: "Scheduled timer to disable TCP KeepAlive after prolonged sleep."
        ),
        ReasonRule(
            keywords: ["mdnsresponder", "upkeep wake"],
            titleKey: "Bonjour / Network Upkeep Wake",
            detailKey: "mDNSResponder wakes periodically to renew LAN Bonjour advertisements and wake-on-LAN proxies."
        ),
        ReasonRule(
            keywords: ["statuskit", "notes", "metomechannel"],
            titleKey: "Apple Notes / StatusKit Sync Wake",
            detailKey: "Background iCloud presence & Notes sync alarm scheduled as user-invisible."
        ),
        ReasonRule(
            keywords: ["acmd.alarm"],
            titleKey: "macOS ACMD Maintenance Alarm",
            detailKey: "Apple background maintenance daemon alarm scheduled during sleep."
        ),
        ReasonRule(
            keywords: ["backupd", "timemachine"],
            titleKey: "Time Machine Auto-Backup Wake",
            detailKey: "Scheduled background wake to run automatic Time Machine snapshots/backups."
        ),
        ReasonRule(
            keywords: ["findmy", "searchparty"],
            titleKey: "Find My Background Beacon Wake",
            detailKey: "Find My network wakes periodically to broadcast/update offline location beacons."
        ),
        ReasonRule(
            keywords: ["softwareupdate"],
            titleKey: "macOS Software Update Check Wake",
            detailKey: "Background wake to check for macOS or security updates."
        ),
        ReasonRule(
            keywords: ["coreduet", "duetexpertd", "dasd"],
            titleKey: "System Background Activity Scheduler (dasd)",
            detailKey: "macOS Duet Activity Scheduler triggered a deferred background maintenance wake."
        ),
        ReasonRule(
            keywords: ["wifibt", "outboxnotempty"],
            titleKey: "Wi-Fi / Bluetooth Hardware Wake",
            detailKey: "Wireless chip (Wi-Fi or Bluetooth) signaled SMC to wake the Mac from sleep."
        ),
        ReasonRule(
            keywords: ["usb-c_plug", "ac_attach"],
            titleKey: "Power Adapter / USB-C Event Wake",
            detailKey: "Connecting or disconnecting USB-C power/accessory triggered a wake."
        ),
        ReasonRule(
            keywords: ["lidopen", "pwrb", "hid", "keyboard", "mouse"],
            titleKey: "User Physical Wake (Lid / Input)",
            detailKey: "Normal user wake from opening lid, power button, or input device."
        ),
        ReasonRule(
            keywords: ["rtc/sleepservice", "rtc/maintenance", "rtc"],
            titleKey: "Hardware RTC Scheduled Timer Wake",
            detailKey: "Real-Time Clock (RTC) hardware alarm woke the Mac for a scheduled maintenance or timer event."
        )
    ]

    static func explainIdentifier(_ raw: String) -> (title: String, detail: String) {
        let lower = raw.lowercased()
        for rule in rules where rule.keywords.contains(where: { lower.contains($0) }) {
            return (
                NSLocalizedString(rule.titleKey, comment: ""),
                NSLocalizedString(rule.detailKey, comment: "")
            )
        }
        if lower.contains("user-invisible") {
            return (
                NSLocalizedString("macOS Hidden Background Alarm", comment: ""),
                NSLocalizedString("User-invisible alarm scheduled automatically by a macOS system daemon.", comment: "")
            )
        }
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return (
            cleaned.isEmpty ? NSLocalizedString("Scheduled Power Event", comment: "") : cleaned,
            NSLocalizedString("Recorded in macOS power management wake log.", comment: "")
        )
    }

    static func loadWakeReasonReport() -> WakeReasonReport {
        if CommandLine.arguments.contains("--demo") {
            return makeDemoReport()
        }

        let report: WakeReasonReport = autoreleasepool {
            let rawLog = LaunchdInspector.runQuickCommand("/usr/bin/pmset", arguments: ["-g", "log"])
            let events = parsePmsetLog(rawLog, limit: 30)
            let grouped = Dictionary(grouping: events, by: \.culpritTitle)
            var summaries: [WakeReasonSummaryItem] = []
            for (title, list) in grouped {
                summaries.append(WakeReasonSummaryItem(id: title, title: title, count: list.count))
            }
            summaries.sort { lhs, rhs in
                if lhs.count != rhs.count {
                    return lhs.count > rhs.count
                }
                return lhs.title < rhs.title
            }
            let intercepted = WakeGuardService.readInterceptedRecords()
            return WakeReasonReport(
                events: events,
                topCulprits: Array(summaries.prefix(6)),
                interceptedRecords: intercepted
            )
        }
        malloc_zone_pressure_relief(nil, 0)
        return report
    }

    static func parsePmsetLog(_ text: String, limit: Int = 30) -> [WakeReasonEvent] {
        var latestStarredRequest: PendingWakeRequest?
        var parsedEvents: [WakeReasonEvent] = []

        for rawLine in text.components(separatedBy: .newlines) {
            if rawLine.contains(" Wake Requests ") {
                if let starred = extractStarredWakeRequest(from: rawLine) {
                    latestStarredRequest = starred
                }
                continue
            }

            let isDarkWake = rawLine.contains(" DarkWake ") && rawLine.contains("due to ")
            let isFullWake = rawLine.contains(" Wake ") && rawLine.contains("due to ")
            guard isDarkWake || isFullWake else { continue }

            let (event, consumedStarred) = buildWakeEvent(
                from: rawLine,
                isDarkWake: isDarkWake,
                index: parsedEvents.count,
                latestRequest: latestStarredRequest
            )
            parsedEvents.append(event)
            if consumedStarred {
                latestStarredRequest = nil
            }
        }

        return Array(parsedEvents.reversed().prefix(limit))
    }

    private static func buildWakeEvent(
        from rawLine: String,
        isDarkWake: Bool,
        index: Int,
        latestRequest: PendingWakeRequest?
    ) -> (WakeReasonEvent, Bool) {
        let timestamp = String(rawLine.prefix(19))
        let dueToPart = extractAfter("due to ", in: rawLine)
        let hardwareTrigger = dueToPart.components(separatedBy: " Using ").first?
            .trimmingCharacters(in: .whitespaces) ?? dueToPart
        let isRTCScheduled = hardwareTrigger.lowercased().contains("rtc")
        let matchedRequest = isRTCScheduled ? latestRequest : nil
        let lookupKey = if let req = matchedRequest {
            "\(req.info) \(req.requestType) \(req.process) \(hardwareTrigger)"
        } else {
            hardwareTrigger
        }

        let explained = explainIdentifier(lookupKey)
        let rawDetail = if let req = matchedRequest {
            "\(req.process) · \(req.requestType)" + (req.info.isEmpty ? "" : " · \(req.info)")
        } else {
            hardwareTrigger
        }

        let event = WakeReasonEvent(
            id: "wake:\(index):\(timestamp)",
            timestamp: timestamp,
            kindLabel: isDarkWake
                ? NSLocalizedString("DarkWake", comment: "")
                : NSLocalizedString("FullWake", comment: ""),
            isDarkWake: isDarkWake,
            durationText: extractDuration(from: rawLine),
            batteryText: extractBatteryCharge(from: rawLine),
            hardwareTrigger: hardwareTrigger,
            culpritProcess: matchedRequest?.process,
            culpritTitle: explained.title,
            explanation: explained.detail,
            rawDetail: rawDetail
        )
        return (event, isRTCScheduled)
    }

    private static func extractStarredWakeRequest(from line: String) -> PendingWakeRequest? {
        guard let start = line.range(of: "[*process=") else { return nil }
        let suffix = line[start.upperBound...]
        guard let end = suffix.firstIndex(of: "]") else { return nil }
        let block = String(suffix[..<end])

        let process = block.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? "powerd"
        let requestType = extractTokenValue(key: "request=", in: block) ?? ""
        let info = extractQuotedValue(key: "info=", in: block) ?? ""
        return PendingWakeRequest(process: process, requestType: requestType, info: info)
    }

    private static func extractAfter(_ needle: String, in text: String) -> String {
        guard let range = text.range(of: needle) else { return "" }
        return String(text[range.upperBound...]).trimmingCharacters(in: .whitespaces)
    }

    private static func extractTokenValue(key: String, in text: String) -> String? {
        guard let range = text.range(of: key) else { return nil }
        let rest = text[range.upperBound...]
        return rest.split(whereSeparator: \.isWhitespace).first.map(String.init)
    }

    private static func extractQuotedValue(key: String, in text: String) -> String? {
        guard let range = text.range(of: "\(key)\"") else { return nil }
        let rest = text[range.upperBound...]
        guard let endQuote = rest.firstIndex(of: "\"") else { return nil }
        return String(rest[..<endQuote])
    }

    private static func extractBatteryCharge(from line: String) -> String? {
        guard let range = line.range(of: "Charge:") else { return nil }
        let rest = line[range.upperBound...]
        guard let end = rest.firstIndex(of: ")") else { return nil }
        return String(rest[..<end])
    }

    private static func extractDuration(from line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasSuffix(" secs") else { return nil }
        let tokens = trimmed.split(whereSeparator: \.isWhitespace)
        guard tokens.count >= 2, let secs = tokens.dropLast().last else { return nil }
        return "\(secs)s"
    }

    private static func makeDemoReport() -> WakeReasonReport {
        let sample = WakeReasonEvent(
            id: "demo-w1",
            timestamp: "2026-12-15 03:15:40",
            kindLabel: NSLocalizedString("DarkWake", comment: ""),
            isDarkWake: true,
            durationText: "6s",
            batteryText: "57%",
            hardwareTrigger: "rtc/Maintenance",
            culpritProcess: "powerd",
            culpritTitle: NSLocalizedString("Apple Analytics & Telemetry Wake", comment: ""),
            explanation: NSLocalizedString(
                "System usage analytics timer (user-invisible). Turn off Analytics & Improvements in System Settings -> Privacy.",
                comment: ""
            ),
            rawDetail: "powerd · UserWake · com.apple.alarm.user-invisible-com.apple.osanalytics.hardhighengagementtimer"
        )
        return WakeReasonReport(
            events: [sample],
            topCulprits: [WakeReasonSummaryItem(id: sample.culpritTitle, title: sample.culpritTitle, count: 1)],
            interceptedRecords: []
        )
    }
}
