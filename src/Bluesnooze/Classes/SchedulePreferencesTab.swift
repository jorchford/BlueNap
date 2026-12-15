//
//  SchedulePreferencesTab.swift
//  Bluesnooze
//
//  Created on 2026-12-15.
//

import SwiftUI

enum UnifiedScheduleTabFilter: String, CaseIterable, Identifiable {
    case all
    case power
    case launchd
    case crontab

    var id: String {
        rawValue
    }

    var localizedTitle: String {
        switch self {
        case .all:
            NSLocalizedString("All Timers", comment: "")
        case .power:
            NSLocalizedString("Power (pmset)", comment: "")
        case .launchd:
            NSLocalizedString("LaunchAgents", comment: "")
        case .crontab:
            "Crontab"
        }
    }
}

struct SchedulePreferencesTab: View {
    @State private var powerSnapshot: PowerScheduleSnapshot = .init()
    @State private var launchdSnapshot: StartupSnapshot = .init()
    @State private var cronSnapshot: CrontabSnapshot = .init()
    @State private var selectedFilter: UnifiedScheduleTabFilter = .all
    @State private var includeSystemWakes = false
    @State private var isBusy = false
    @State private var isAddSheetPresented = false
    @State private var statusBannerText: String?
    @State private var isErrorBanner = false

    private var visiblePowerItems: [PowerScheduleItem] {
        powerSnapshot.items(matching: includeSystemWakes ? .all : .focused)
    }

    private var visibleLaunchdItems: [StartupProgramItem] {
        includeSystemWakes ? launchdSnapshot.items : launchdSnapshot.items.filter { !$0.isAppleSystemItem }
    }

    private var totalTrashCount: Int {
        powerSnapshot.trashedItems.count + launchdSnapshot.trashedItems.count + cronSnapshot.trashedItems.count
    }

    private var totalActiveCount: Int {
        powerSnapshot.activeCount + launchdSnapshot.enabledCount + cronSnapshot.items.filter(\.isEnabled).count
    }

    private var totalDisabledCount: Int {
        powerSnapshot.disabledCount + launchdSnapshot.disabledCount + cronSnapshot.items.filter { !$0.isEnabled }.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            PowerScheduleOverviewCard(
                activeCount: totalActiveCount,
                disabledCount: totalDisabledCount,
                launchdCount: launchdSnapshot.items.count,
                cronCount: cronSnapshot.items.count,
                trashCount: totalTrashCount,
                isBusy: isBusy,
                statusBannerText: statusBannerText,
                isErrorBanner: isErrorBanner,
                onRefresh: { reloadAll() },
                onAddSchedule: { isAddSheetPresented = true },
                onDismissBanner: { statusBannerText = nil }
            )

            schedulesListCard
            unifiedTrashCard
        }
        .sheet(isPresented: $isAddSheetPresented) {
            PowerScheduleAddSheet(
                onSavePower: { eventType, trigger in
                    isAddSheetPresented = false
                    runAction {
                        let out = try await PowerScheduleService.shared.createSchedule(eventType: eventType, trigger: trigger)
                        powerSnapshot = out.snapshot
                        return out.message
                    }
                },
                onSaveCron: { expr, cmd in
                    isAddSheetPresented = false
                    runAction {
                        let out = try await CrontabScheduleService.shared.addEntry(expression: expr, command: cmd)
                        cronSnapshot = out.snapshot
                        return out.message
                    }
                },
                onCancel: {
                    isAddSheetPresented = false
                }
            )
        }
        .onAppear {
            reloadAll()
        }
    }

    private var schedulesListCard: some View {
        scheduleLiquidCard {
            HStack(spacing: 6) {
                ForEach(UnifiedScheduleTabFilter.allCases) { filter in
                    filterPill(for: filter)
                }

                Spacer()

                Toggle(isOn: $includeSystemWakes) {
                    Text(NSLocalizedString("System Wakes", comment: ""))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .toggleStyle(.checkbox)
                .controlSize(.small)
            }

            Divider()

            let showPower = selectedFilter == .all || selectedFilter == .power
            let showLaunchd = selectedFilter == .all || selectedFilter == .launchd
            let showCron = selectedFilter == .all || selectedFilter == .crontab
            let hasAnyRow = (showPower && !visiblePowerItems.isEmpty)
                || (showLaunchd && !visibleLaunchdItems.isEmpty)
                || (showCron && !cronSnapshot.items.isEmpty)

            if !hasAnyRow {
                ScheduleEmptyPlaceholderView(
                    systemWakeCount: includeSystemWakes ? 0 : powerSnapshot.systemWakeCount,
                    onShowSystemWakes: {
                        withAnimation(.snappy) { includeSystemWakes = true }
                    }
                )
            } else {
                LazyVStack(spacing: 10) {
                    if showPower {
                        ForEach(visiblePowerItems) { item in
                            PowerScheduleRowCard(
                                item: item,
                                isBusy: isBusy,
                                onToggleEnable: { togglePowerItem(item) },
                                onDeleteToTrash: {
                                    runAction {
                                        let out = try await PowerScheduleService.shared.moveToTrash(item)
                                        powerSnapshot = out.snapshot
                                        return out.message
                                    }
                                }
                            )
                        }
                    }

                    if showLaunchd {
                        ForEach(visibleLaunchdItems) { item in
                            LaunchdTimedRowCard(
                                item: item,
                                isBusy: isBusy,
                                onToggleEnable: { toggleLaunchdItem(item) },
                                onDeleteToTrash: {
                                    runAction {
                                        let out = try await StartupManagerService.shared.moveToTrash(item, onlyTimed: true)
                                        launchdSnapshot = out.snapshot
                                        return out.message
                                    }
                                }
                            )
                        }
                    }

                    if showCron {
                        ForEach(cronSnapshot.items) { item in
                            CrontabScheduleRowCard(
                                item: item,
                                isBusy: isBusy,
                                onToggleEnable: {
                                    runAction {
                                        let out = try await CrontabScheduleService.shared.setEnabled(!item.isEnabled, for: item)
                                        cronSnapshot = out.snapshot
                                        return out.message
                                    }
                                },
                                onDeleteToTrash: {
                                    runAction {
                                        let out = try await CrontabScheduleService.shared.moveToTrash(item)
                                        cronSnapshot = out.snapshot
                                        return out.message
                                    }
                                }
                            )
                        }
                    }
                }
            }
        }
    }

    private var unifiedTrashCard: some View {
        UnifiedScheduleTrashCard(
            powerTrash: powerSnapshot.trashedItems,
            launchdTrash: launchdSnapshot.trashedItems,
            cronTrash: cronSnapshot.trashedItems,
            isBusy: isBusy,
            onEmptyAll: {
                runAction {
                    powerSnapshot = try await PowerScheduleService.shared.emptyTrash().snapshot
                    launchdSnapshot = try await StartupManagerService.shared.emptyTrash(onlyTimed: true).snapshot
                    cronSnapshot = try await CrontabScheduleService.shared.emptyTrash().snapshot
                    return NSLocalizedString("Backup trash emptied.", comment: "")
                }
            },
            onRestorePower: { item in
                runAction {
                    let out = try await PowerScheduleService.shared.restoreFromTrash(item)
                    powerSnapshot = out.snapshot
                    return out.message
                }
            },
            onDeletePower: { item in
                runAction {
                    let out = try await PowerScheduleService.shared.deletePermanently(item)
                    powerSnapshot = out.snapshot
                    return out.message
                }
            },
            onRestoreLaunchd: { item in
                runAction {
                    let out = try await StartupManagerService.shared.restoreFromTrash(item, onlyTimed: true)
                    launchdSnapshot = out.snapshot
                    return out.message
                }
            },
            onDeleteLaunchd: { item in
                runAction {
                    let out = try await StartupManagerService.shared.deletePermanently(item, onlyTimed: true)
                    launchdSnapshot = out.snapshot
                    return out.message
                }
            },
            onRestoreCron: { item in
                runAction {
                    let out = try await CrontabScheduleService.shared.restoreFromTrash(item)
                    cronSnapshot = out.snapshot
                    return out.message
                }
            },
            onDeleteCron: { item in
                runAction {
                    let out = try await CrontabScheduleService.shared.deletePermanently(item)
                    cronSnapshot = out.snapshot
                    return out.message
                }
            }
        )
    }

    private func filterCount(for filter: UnifiedScheduleTabFilter) -> Int {
        switch filter {
        case .all:
            visiblePowerItems.count + visibleLaunchdItems.count + cronSnapshot.items.count
        case .power:
            visiblePowerItems.count
        case .launchd:
            visibleLaunchdItems.count
        case .crontab:
            cronSnapshot.items.count
        }
    }

    private func filterPill(for filter: UnifiedScheduleTabFilter) -> some View {
        let isSelected = selectedFilter == filter
        return Button {
            withAnimation(.snappy(duration: 0.25)) { selectedFilter = filter }
        } label: {
            HStack(spacing: 4) {
                Text(filter.localizedTitle)
                    .font(.caption.weight(.medium))
                Text("\(filterCount(for: filter))")
                    .font(.system(size: 10, weight: .bold))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(
                        isSelected ? Color.accentColor.opacity(0.22) : Color.secondary.opacity(0.15),
                        in: Capsule()
                    )
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(isSelected ? AnyShapeStyle(.tint.opacity(0.16)) : AnyShapeStyle(.clear), in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(isSelected ? Color.accentColor.opacity(0.35) : Color.secondary.opacity(0.2), lineWidth: 1)
            )
            .foregroundStyle(isSelected ? Color.primary : Color.secondary)
        }
        .buttonStyle(.plain)
    }

    private func reloadAll() {
        Task {
            async let powerLoad = PowerScheduleService.shared.loadSnapshot()
            async let launchdLoad = StartupManagerService.shared.loadSnapshot(onlyTimed: true)
            async let cronLoad = CrontabScheduleService.shared.loadSnapshot()
            (powerSnapshot, launchdSnapshot, cronSnapshot) = await (powerLoad, launchdLoad, cronLoad)
        }
    }

    private func togglePowerItem(_ item: PowerScheduleItem) {
        runAction {
            let out = item.state == .active
                ? try await PowerScheduleService.shared.disable(item)
                : try await PowerScheduleService.shared.enable(item)
            powerSnapshot = out.snapshot
            return out.message
        }
    }

    private func toggleLaunchdItem(_ item: StartupProgramItem) {
        runAction {
            let out = item.isEnabled
                ? try await StartupManagerService.shared.disable(item, onlyTimed: true)
                : try await StartupManagerService.shared.enable(item, onlyTimed: true)
            launchdSnapshot = out.snapshot
            return out.message
        }
    }

    private func runAction(_ operation: @escaping @MainActor () async throws -> String) {
        isBusy = true
        Task {
            defer { isBusy = false }
            do {
                let message = try await operation()
                isErrorBanner = false
                statusBannerText = message
            } catch {
                isErrorBanner = true
                statusBannerText = error.localizedDescription
                reloadAll()
            }
        }
    }
}
