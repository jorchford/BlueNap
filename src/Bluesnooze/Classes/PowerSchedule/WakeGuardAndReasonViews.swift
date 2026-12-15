//
//  WakeGuardAndReasonViews.swift
//  Bluesnooze
//
//  Created on 2026-12-16.
//

import SwiftUI

struct WakeGuardControlCard: View {
    let status: WakeGuardStatus
    @Binding var cancelRepeating: Bool
    let isBusy: Bool
    let onToggleGuard: (Bool) -> Void
    let onCancelAllNow: () -> Void
    let onTogglePowerNapWomp: (Bool) -> Void

    private var isPowerNapOrWompOn: Bool {
        status.powerNapEnabled == true || status.wompEnabled == true
    }

    var body: some View {
        scheduleLiquidCard {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: status.isGuardEnabled ? "shield.checkered" : "shield.slash")
                    .font(.title3)
                    .foregroundStyle(status.isGuardEnabled ? Color.green : Color.orange)
                    .frame(width: 34, height: 34)
                    .background(
                        (status.isGuardEnabled ? Color.green : Color.orange).opacity(0.14),
                        in: Circle()
                    )

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(NSLocalizedString("Auto-Block All Scheduled Wakes", comment: ""))
                            .font(.subheadline.weight(.semibold))

                        Text(
                            status.isGuardEnabled
                                ? NSLocalizedString("Guard Active", comment: "")
                                : NSLocalizedString("Off", comment: "")
                        )
                        .font(.system(size: 10, weight: .bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            (status.isGuardEnabled ? Color.green : Color.secondary).opacity(0.16),
                            in: Capsule()
                        )
                        .foregroundStyle(status.isGuardEnabled ? Color.green : Color.secondary)
                    }

                    Text(
                        NSLocalizedString(
                            "Automatically clears hidden macOS user-invisible alarms " +
                                "(AutoWake WatchPaths + 30m sweep) to prevent overnight wakeups & sleep panics.",
                            comment: ""
                        )
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                Spacer(minLength: 8)

                Toggle("", isOn: Binding(
                    get: { status.isGuardEnabled },
                    set: { onToggleGuard($0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .disabled(isBusy)
            }

            Divider()

            HStack(spacing: 10) {
                Toggle(isOn: $cancelRepeating) {
                    Text(NSLocalizedString("Also cancel repeating power rules (pmset repeat)", comment: ""))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .toggleStyle(.checkbox)
                .controlSize(.small)
                .disabled(isBusy)

                Spacer()

                Button(action: onCancelAllNow) {
                    Label(NSLocalizedString("Clear All Now", comment: ""), systemImage: "xmark.circle")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isBusy)
            }

            if status.powerNapEnabled != nil || status.wompEnabled != nil {
                HStack(spacing: 8) {
                    powerSettingBadge(
                        label: "Power Nap",
                        isOn: status.powerNapEnabled ?? false
                    )
                    powerSettingBadge(
                        label: NSLocalizedString("Wake for Network", comment: ""),
                        isOn: status.wompEnabled ?? false
                    )

                    Spacer()

                    Button {
                        onTogglePowerNapWomp(!isPowerNapOrWompOn)
                    } label: {
                        Text(
                            isPowerNapOrWompOn
                                ? NSLocalizedString("Disable Power Nap & Network Wake", comment: "")
                                : NSLocalizedString("Restore Power Nap & Network Wake", comment: "")
                        )
                        .font(.caption2.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(isBusy)
                }
            }
        }
    }

    private func powerSettingBadge(label: String, isOn: Bool) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(isOn ? Color.orange : Color.green)
                .frame(width: 6, height: 6)
            Text("\(label): \(isOn ? NSLocalizedString("On", comment: "") : NSLocalizedString("Off", comment: ""))")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Color.primary.opacity(0.05), in: Capsule())
    }
}

struct WakeReasonListSection: View {
    let report: WakeReasonReport
    let isLoading: Bool
    let isBusy: Bool
    let onRefresh: () -> Void
    let onClearInterceptedLog: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(NSLocalizedString("Scheduled Wake & Startup Causes", comment: ""))
                        .font(.subheadline.weight(.semibold))
                    Text(
                        NSLocalizedString(
                            "Correlates macOS pmset power logs with Wake Requests (*process) to pinpoint what woke your sleeping Mac.",
                            comment: ""
                        )
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer()
                Button(action: onRefresh) {
                    Label(NSLocalizedString("Analyze Logs", comment: ""), systemImage: "arrow.clockwise")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isLoading)
            }

            if !report.topCulprits.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(report.topCulprits) { culprit in
                            HStack(spacing: 5) {
                                Text(culprit.title)
                                    .font(.caption2.weight(.medium))
                                Text("×\(culprit.count)")
                                    .font(.system(size: 10, weight: .bold))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.purple.opacity(0.18), in: Capsule())
                                    .foregroundStyle(.purple)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Color.primary.opacity(0.05), in: Capsule())
                        }
                    }
                }
            }

            if !report.interceptedRecords.isEmpty {
                interceptedBlockView
            }

            if isLoading, report.events.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(NSLocalizedString("Reading macOS wake logs…", comment: ""))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 8)
            } else if report.events.isEmpty {
                Text(NSLocalizedString("No recent sleep/wake log records found.", comment: ""))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else {
                LazyVStack(spacing: 8) {
                    ForEach(report.events) { event in
                        WakeReasonEventRow(event: event)
                    }
                }
            }
        }
    }

    private var interceptedBlockView: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(
                    String(
                        format: NSLocalizedString("Auto-Blocked Hidden Wakes (%d)", comment: ""),
                        report.interceptedRecords.count
                    ),
                    systemImage: "hand.raised.fill"
                )
                .font(.caption.weight(.semibold))
                .foregroundStyle(.green)

                Spacer()

                Button(NSLocalizedString("Clear Log", comment: ""), action: onClearInterceptedLog)
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(isBusy)
            }

            LazyVStack(spacing: 6) {
                ForEach(report.interceptedRecords.prefix(10)) { record in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(record.friendlyTitle)
                                .font(.caption.weight(.semibold))
                            Spacer()
                            Text(record.timestamp)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.tertiary)
                        }
                        Text(record.rawLine)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(record.rawLine)
                    }
                    .padding(8)
                    .background(Color.green.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
        }
    }
}

struct WakeReasonEventRow: View {
    let event: WakeReasonEvent

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: event.isDarkWake ? "moon.stars.fill" : "sun.max.fill")
                    .font(.caption)
                    .foregroundStyle(event.isDarkWake ? .purple : .orange)

                Text(event.culpritTitle)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)

                Text(event.kindLabel)
                    .font(.system(size: 9.5, weight: .bold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background((event.isDarkWake ? Color.purple : Color.orange).opacity(0.15), in: Capsule())
                    .foregroundStyle(event.isDarkWake ? .purple : .orange)

                if let dur = event.durationText {
                    Text(dur)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                if let batt = event.batteryText {
                    Text(batt)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Text(event.timestamp)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }

            Text(event.explanation)
                .font(.caption)
                .foregroundStyle(.secondary)

            Text(event.rawDetail)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(event.rawDetail)
        }
        .padding(10)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.05), lineWidth: 1)
        )
    }
}
