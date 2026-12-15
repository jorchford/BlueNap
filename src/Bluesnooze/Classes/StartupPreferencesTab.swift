//
//  StartupPreferencesTab.swift
//  Bluesnooze
//
//  Created on 2026-12-15.
//

import SwiftUI

struct StartupPreferencesTab: View {
    @State private var snapshot: StartupSnapshot = .init()
    @State private var selectedFilter: StartupFilter = .all
    @State private var searchText: String = ""
    @State private var isBusy: Bool = false
    @State private var statusBannerText: String?
    @State private var isErrorBanner: Bool = false

    private var filteredItems: [StartupProgramItem] {
        snapshot.filtered(by: selectedFilter, searchQuery: searchText)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            overviewCard
            listCard
            trashCard
        }
        .onAppear {
            reload()
        }
    }

    private var overviewCard: some View {
        scheduleLiquidCard {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: "bolt.circle.fill")
                    .font(.title2)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 38, height: 38)
                    .background(Color.accentColor.opacity(0.12), in: Circle())

                VStack(alignment: .leading, spacing: 3) {
                    Text(NSLocalizedString("Startup Programs & Background Services", comment: ""))
                        .font(.headline)
                    Text(
                        NSLocalizedString(
                            "Inspect exact plist and executable file locations, detect broken leftovers, and control startup items.",
                            comment: ""
                        )
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                Spacer()

                Button {
                    reload()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isBusy)
                .help(NSLocalizedString("Refresh startup items", comment: ""))
            }

            HStack(spacing: 8) {
                metricPill(title: NSLocalizedString("Running", comment: ""), count: snapshot.runningCount, color: .green)
                metricPill(title: NSLocalizedString("Enabled", comment: ""), count: snapshot.enabledCount, color: .blue)
                metricPill(title: NSLocalizedString("Disabled", comment: ""), count: snapshot.disabledCount, color: .orange)
                if snapshot.brokenCount > 0 {
                    metricPill(title: NSLocalizedString("Target Missing", comment: ""), count: snapshot.brokenCount, color: .red)
                }
                metricPill(title: NSLocalizedString("Backup Trash", comment: ""), count: snapshot.trashedItems.count, color: .secondary)
            }

            // Instant Search Bar
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField(
                    NSLocalizedString("Filter by name, bundle ID, or file path…", comment: ""),
                    text: $searchText
                )
                .textFieldStyle(.plain)
                .font(.caption)

                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 9, style: .continuous))

            if let banner = statusBannerText, !banner.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: isErrorBanner ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(isErrorBanner ? .orange : .green)
                        .font(.caption)
                    Text(banner)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        statusBannerText = nil
                    } label: {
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

    private var listCard: some View {
        scheduleLiquidCard {
            HStack(spacing: 6) {
                ForEach(StartupFilter.allCases) { filter in
                    if filter != .broken || snapshot.brokenCount > 0 || selectedFilter == .broken {
                        filterPill(for: filter)
                    }
                }
                Spacer()
            }

            Divider()

            if filteredItems.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.seal")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                    Text(NSLocalizedString("No matching startup items found.", comment: ""))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 8)
            } else {
                LazyVStack(spacing: 10) {
                    ForEach(filteredItems) { item in
                        StartupItemRowCard(
                            item: item,
                            isBusy: isBusy,
                            onToggleEnable: {
                                toggleStartupItem(item)
                            },
                            onDeleteToTrash: {
                                runAction {
                                    try await StartupManagerService.shared.moveToTrash(item)
                                }
                            }
                        )
                    }
                }
            }
        }
    }

    private var trashCard: some View {
        scheduleLiquidCard {
            HStack {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.up.trash")
                        .foregroundStyle(.secondary)
                    Text(NSLocalizedString("Backup Trash", comment: ""))
                        .font(.headline)
                    Text("\(snapshot.trashedItems.count)")
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.16), in: Capsule())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if !snapshot.trashedItems.isEmpty {
                    Button(role: .destructive) {
                        runAction {
                            try await StartupManagerService.shared.emptyTrash()
                        }
                    } label: {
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
                    "Deleted LaunchAgent and LaunchDaemon plist files are backed up here and can be restored to their original paths.",
                    comment: ""
                )
            )
            .font(.caption)
            .foregroundStyle(.secondary)

            if !snapshot.trashedItems.isEmpty {
                LazyVStack(spacing: 8) {
                    ForEach(snapshot.trashedItems) { item in
                        StartupTrashRowView(
                            item: item,
                            isBusy: isBusy,
                            onRestore: {
                                runAction {
                                    try await StartupManagerService.shared.restoreFromTrash(item)
                                }
                            },
                            onDeletePermanently: {
                                runAction {
                                    try await StartupManagerService.shared.deletePermanently(item)
                                }
                            }
                        )
                    }
                }
            }
        }
    }

    private func filterCount(for filter: StartupFilter) -> Int {
        snapshot.filtered(by: filter, searchQuery: "").count
    }

    private func filterPill(for filter: StartupFilter) -> some View {
        let isSelected = selectedFilter == filter
        return Button {
            withAnimation(.snappy(duration: 0.25)) {
                selectedFilter = filter
            }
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
            .background(
                isSelected ? AnyShapeStyle(.tint.opacity(0.16)) : AnyShapeStyle(.clear),
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .strokeBorder(isSelected ? Color.accentColor.opacity(0.35) : Color.secondary.opacity(0.2), lineWidth: 1)
            )
            .foregroundStyle(isSelected ? Color.primary : Color.secondary)
        }
        .buttonStyle(.plain)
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

    private func reload() {
        Task {
            snapshot = await StartupManagerService.shared.loadSnapshot(onlyTimed: false)
        }
    }

    private func toggleStartupItem(_ item: StartupProgramItem) {
        if item.isEnabled {
            runAction {
                try await StartupManagerService.shared.disable(item)
            }
        } else {
            runAction {
                try await StartupManagerService.shared.enable(item)
            }
        }
    }

    private func runAction(_ operation: @escaping @Sendable () async throws -> StartupActionOutcome) {
        isBusy = true
        Task {
            defer { isBusy = false }
            do {
                let outcome = try await operation()
                snapshot = outcome.snapshot
                isErrorBanner = false
                statusBannerText = outcome.message
            } catch {
                isErrorBanner = true
                statusBannerText = error.localizedDescription
                snapshot = await StartupManagerService.shared.loadSnapshot(onlyTimed: false)
            }
        }
    }
}
