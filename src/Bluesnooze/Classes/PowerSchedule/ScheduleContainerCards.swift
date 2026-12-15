//
//  ScheduleContainerCards.swift
//  Bluesnooze
//
//  Created on 2026-12-15.
//

import SwiftUI

struct PowerScheduleOverviewCard: View {
    let activeCount: Int
    let disabledCount: Int
    let launchdCount: Int
    let cronCount: Int
    let trashCount: Int
    let isBusy: Bool
    let statusBannerText: String?
    let isErrorBanner: Bool
    let onRefresh: () -> Void
    let onAddSchedule: () -> Void
    let onDismissBanner: () -> Void

    var body: some View {
        scheduleLiquidCard {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: "calendar.badge.clock")
                    .font(.title2)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 38, height: 38)
                    .background(Color.accentColor.opacity(0.12), in: Circle())

                VStack(alignment: .leading, spacing: 3) {
                    Text(NSLocalizedString("macOS Scheduled Tasks", comment: ""))
                        .font(.headline)
                    Text(
                        NSLocalizedString(
                            "Unified control for macOS power timers (pmset), timed LaunchAgents, and Crontab jobs.",
                            comment: ""
                        )
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                Spacer()

                Button(action: onRefresh) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isBusy)
                .help(NSLocalizedString("Refresh schedules", comment: ""))

                Button(action: onAddSchedule) {
                    Label(NSLocalizedString("Add Schedule", comment: ""), systemImage: "plus")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(isBusy)
            }

            HStack(spacing: 8) {
                metricPill(title: NSLocalizedString("Enabled", comment: ""), count: activeCount, color: .green)
                metricPill(title: NSLocalizedString("Disabled", comment: ""), count: disabledCount, color: .orange)
                metricPill(title: "Launchd", count: launchdCount, color: .indigo)
                metricPill(title: "Crontab", count: cronCount, color: .teal)
                metricPill(title: NSLocalizedString("Backup Trash", comment: ""), count: trashCount, color: .secondary)
            }

            if let banner = statusBannerText, !banner.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: isErrorBanner ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(isErrorBanner ? .orange : .green)
                        .font(.caption)
                    Text(banner)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(action: onDismissBanner) {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(10)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
    }

    private func metricPill(title: String, count: Int, color: Color) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text("\(title): \(count)")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(Color.primary.opacity(0.05), in: Capsule())
    }
}

struct UnifiedScheduleTrashCard: View {
    let powerTrash: [PowerScheduleItem]
    let launchdTrash: [StartupProgramItem]
    let cronTrash: [CrontabScheduleItem]
    let isBusy: Bool
    let onEmptyAll: () -> Void
    let onRestorePower: (PowerScheduleItem) -> Void
    let onDeletePower: (PowerScheduleItem) -> Void
    let onRestoreLaunchd: (StartupProgramItem) -> Void
    let onDeleteLaunchd: (StartupProgramItem) -> Void
    let onRestoreCron: (CrontabScheduleItem) -> Void
    let onDeleteCron: (CrontabScheduleItem) -> Void

    private var totalCount: Int {
        powerTrash.count + launchdTrash.count + cronTrash.count
    }

    var body: some View {
        scheduleLiquidCard {
            HStack {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.up.trash")
                        .foregroundStyle(.secondary)
                    Text(NSLocalizedString("Backup Trash", comment: ""))
                        .font(.headline)
                    Text("\(totalCount)")
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.16), in: Capsule())
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if totalCount > 0 {
                    Button(role: .destructive, action: onEmptyAll) {
                        Text(NSLocalizedString("Empty Trash", comment: ""))
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isBusy)
                }
            }

            Text(
                NSLocalizedString(
                    "Deleted schedules are backed up here so you can restore them to macOS with one click.",
                    comment: ""
                )
            )
            .font(.caption)
            .foregroundStyle(.secondary)

            if totalCount > 0 {
                LazyVStack(spacing: 8) {
                    ForEach(powerTrash) { item in
                        PowerScheduleTrashRowView(
                            item: item,
                            isBusy: isBusy,
                            onRestore: { onRestorePower(item) },
                            onDeletePermanently: { onDeletePower(item) }
                        )
                    }
                    ForEach(launchdTrash) { item in
                        StartupTrashRowView(
                            item: item,
                            isBusy: isBusy,
                            onRestore: { onRestoreLaunchd(item) },
                            onDeletePermanently: { onDeleteLaunchd(item) }
                        )
                    }
                    ForEach(cronTrash) { item in
                        CrontabTrashRowView(
                            item: item,
                            isBusy: isBusy,
                            onRestore: { onRestoreCron(item) },
                            onDeletePermanently: { onDeleteCron(item) }
                        )
                    }
                }
            }
        }
    }
}

@MainActor
func scheduleLiquidCard(@ViewBuilder content: () -> some View) -> some View {
    VStack(alignment: .leading, spacing: 12) {
        content()
    }
    .padding(16)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    .overlay(
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
    )
    .shadow(color: .black.opacity(0.04), radius: 8, x: 0, y: 2)
}

struct ScheduleEmptyPlaceholderView: View {
    let systemWakeCount: Int
    let onShowSystemWakes: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "clock.badge.checkmark")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(NSLocalizedString("No Matching Power Schedules", comment: ""))
                        .font(.subheadline.weight(.medium))
                    Text(
                        NSLocalizedString(
                            "Click 'Add Schedule' above to set up automatic startup, wake, sleep, or cron scripts.",
                            comment: ""
                        )
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }

            if systemWakeCount > 0 {
                HStack(spacing: 8) {
                    Image(systemName: "eye.circle.fill")
                        .foregroundStyle(.purple)
                    Text(
                        String(
                            format: NSLocalizedString("%d hidden macOS background auto-wake events detected.", comment: ""),
                            systemWakeCount
                        )
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    Spacer()
                    Button(NSLocalizedString("Show All Schedules", comment: ""), action: onShowSystemWakes)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
                .padding(10)
                .background(Color.purple.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .padding(.vertical, 4)
    }
}

struct ScheduleRowsListView: View {
    let selectedFilter: UnifiedScheduleTabFilter
    let powerItems: [PowerScheduleItem]
    let launchdItems: [StartupProgramItem]
    let cronItems: [CrontabScheduleItem]
    let hiddenSystemWakeCount: Int
    let isBusy: Bool
    let onShowSystemWakes: () -> Void
    let onTogglePower: (PowerScheduleItem) -> Void
    let onTrashPower: (PowerScheduleItem) -> Void
    let onToggleLaunchd: (StartupProgramItem) -> Void
    let onTrashLaunchd: (StartupProgramItem) -> Void
    let onToggleCron: (CrontabScheduleItem) -> Void
    let onTrashCron: (CrontabScheduleItem) -> Void

    var body: some View {
        let showPower = selectedFilter == .all || selectedFilter == .power
        let showLaunchd = selectedFilter == .all || selectedFilter == .launchd
        let showCron = selectedFilter == .all || selectedFilter == .crontab
        let hasAnyRow = (showPower && !powerItems.isEmpty)
            || (showLaunchd && !launchdItems.isEmpty)
            || (showCron && !cronItems.isEmpty)

        if !hasAnyRow {
            ScheduleEmptyPlaceholderView(
                systemWakeCount: hiddenSystemWakeCount,
                onShowSystemWakes: onShowSystemWakes
            )
        } else {
            LazyVStack(spacing: 10) {
                if showPower {
                    ForEach(powerItems) { item in
                        PowerScheduleRowCard(
                            item: item,
                            isBusy: isBusy,
                            onToggleEnable: { onTogglePower(item) },
                            onDeleteToTrash: { onTrashPower(item) }
                        )
                    }
                }
                if showLaunchd {
                    ForEach(launchdItems) { item in
                        LaunchdTimedRowCard(
                            item: item,
                            isBusy: isBusy,
                            onToggleEnable: { onToggleLaunchd(item) },
                            onDeleteToTrash: { onTrashLaunchd(item) }
                        )
                    }
                }
                if showCron {
                    ForEach(cronItems) { item in
                        CrontabScheduleRowCard(
                            item: item,
                            isBusy: isBusy,
                            onToggleEnable: { onToggleCron(item) },
                            onDeleteToTrash: { onTrashCron(item) }
                        )
                    }
                }
            }
        }
    }
}
