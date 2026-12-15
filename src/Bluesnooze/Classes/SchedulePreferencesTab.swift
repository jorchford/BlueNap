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
    case wakeReasons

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
        case .wakeReasons:
            NSLocalizedString("Wake Causes", comment: "")
        }
    }
}

struct SchedulePreferencesTab: View {
    @State private var powerSnapshot: PowerScheduleSnapshot = .init()
    @State private var launchdSnapshot: StartupSnapshot = .init()
    @State private var cronSnapshot: CrontabSnapshot = .init()
    @State private var guardStatus: WakeGuardStatus = .init()
    @State private var cancelRepeatingWithGuard = false
    @State private var wakeReasonReport: WakeReasonReport = .init()
    @State private var isLoadingWakeReasons = false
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

            WakeGuardControlCard(
                status: guardStatus,
                cancelRepeating: $cancelRepeatingWithGuard,
                isBusy: isBusy,
                onToggleGuard: { enable in
                    runAction {
                        let out = enable
                            ? try await WakeGuardService.shared.enableGuard(cancelRepeating: cancelRepeatingWithGuard)
                            : try await WakeGuardService.shared.disableGuard()
                        guardStatus = out.status
                        powerSnapshot = await PowerScheduleService.shared.loadSnapshot()
                        return out.message
                    }
                },
                onCancelAllNow: {
                    runAction {
                        let out = try await WakeGuardService.shared.cancelAllSchedulesNow(
                            includeRepeating: cancelRepeatingWithGuard
                        )
                        guardStatus = out.status
                        powerSnapshot = await PowerScheduleService.shared.loadSnapshot()
                        return out.message
                    }
                },
                onTogglePowerNapWomp: { enable in
                    runAction {
                        let out = try await WakeGuardService.shared.setPowerNapAndWomp(enabled: enable)
                        guardStatus = out.status
                        return out.message
                    }
                }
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

                if selectedFilter != .wakeReasons {
                    Toggle(isOn: $includeSystemWakes) {
                        Text(NSLocalizedString("System Wakes", comment: ""))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                }
            }

            Divider()

            if selectedFilter == .wakeReasons {
                WakeReasonListSection(
                    report: wakeReasonReport,
                    isLoading: isLoadingWakeReasons,
                    isBusy: isBusy,
                    onRefresh: { reloadWakeReasons() },
                    onClearInterceptedLog: {
                        runAction {
                            guardStatus = try await WakeGuardService.shared.clearInterceptedLog()
                            reloadWakeReasons()
                            return NSLocalizedString("Cleared intercepted wake logs.", comment: "")
                        }
                    }
                )
            } else {
                ScheduleRowsListView(
                    selectedFilter: selectedFilter,
                    powerItems: visiblePowerItems,
                    launchdItems: visibleLaunchdItems,
                    cronItems: cronSnapshot.items,
                    hiddenSystemWakeCount: includeSystemWakes ? 0 : powerSnapshot.systemWakeCount,
                    isBusy: isBusy,
                    onShowSystemWakes: { withAnimation(.snappy) { includeSystemWakes = true } },
                    onTogglePower: { togglePowerItem($0) },
                    onTrashPower: { item in
                        runAction {
                            let out = try await PowerScheduleService.shared.moveToTrash(item)
                            powerSnapshot = out.snapshot
                            return out.message
                        }
                    },
                    onToggleLaunchd: { toggleLaunchdItem($0) },
                    onTrashLaunchd: { item in
                        runAction {
                            let out = try await StartupManagerService.shared.moveToTrash(item, onlyTimed: true)
                            launchdSnapshot = out.snapshot
                            return out.message
                        }
                    },
                    onToggleCron: { item in
                        runAction {
                            let out = try await CrontabScheduleService.shared.setEnabled(!item.isEnabled, for: item)
                            cronSnapshot = out.snapshot
                            return out.message
                        }
                    },
                    onTrashCron: { item in
                        runAction {
                            let out = try await CrontabScheduleService.shared.moveToTrash(item)
                            cronSnapshot = out.snapshot
                            return out.message
                        }
                    }
                )
            }
        }
        .onChange(of: selectedFilter) { _, next in
            if next == .wakeReasons, wakeReasonReport.events.isEmpty {
                reloadWakeReasons()
            }
        }
    }
}

private extension SchedulePreferencesTab {
    var unifiedTrashCard: some View {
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

    func filterCount(for filter: UnifiedScheduleTabFilter) -> Int {
        switch filter {
        case .all:
            visiblePowerItems.count + visibleLaunchdItems.count + cronSnapshot.items.count
        case .power:
            visiblePowerItems.count
        case .launchd:
            visibleLaunchdItems.count
        case .crontab:
            cronSnapshot.items.count
        case .wakeReasons:
            wakeReasonReport.events.count
        }
    }

    func filterPill(for filter: UnifiedScheduleTabFilter) -> some View {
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

    func reloadAll() {
        Task {
            async let powerLoad = PowerScheduleService.shared.loadSnapshot()
            async let launchdLoad = StartupManagerService.shared.loadSnapshot(onlyTimed: true)
            async let cronLoad = CrontabScheduleService.shared.loadSnapshot()
            async let guardLoad = WakeGuardService.shared.loadStatus()
            (powerSnapshot, launchdSnapshot, cronSnapshot, guardStatus) = await (powerLoad, launchdLoad, cronLoad, guardLoad)
            cancelRepeatingWithGuard = guardStatus.cancelRepeating
            if selectedFilter == .wakeReasons {
                reloadWakeReasons()
            }
        }
    }

    func reloadWakeReasons() {
        isLoadingWakeReasons = true
        Task.detached(priority: .userInitiated) {
            let report = WakeReasonAnalyzer.loadWakeReasonReport()
            await MainActor.run {
                wakeReasonReport = report
                isLoadingWakeReasons = false
            }
        }
    }

    func togglePowerItem(_ item: PowerScheduleItem) {
        runAction {
            let out = item.state == .active
                ? try await PowerScheduleService.shared.disable(item)
                : try await PowerScheduleService.shared.enable(item)
            powerSnapshot = out.snapshot
            return out.message
        }
    }

    func toggleLaunchdItem(_ item: StartupProgramItem) {
        runAction {
            let out = item.isEnabled
                ? try await StartupManagerService.shared.disable(item, onlyTimed: true)
                : try await StartupManagerService.shared.enable(item, onlyTimed: true)
            launchdSnapshot = out.snapshot
            return out.message
        }
    }

    func runAction(_ operation: @escaping @MainActor () async throws -> String) {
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
