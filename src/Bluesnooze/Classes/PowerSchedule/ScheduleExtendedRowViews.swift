//
//  ScheduleExtendedRowViews.swift
//  Bluesnooze
//
//  Created on 2026-12-15.
//

import SwiftUI

struct LaunchdTimedRowCard: View {
    let item: StartupProgramItem
    let isBusy: Bool
    let onToggleEnable: () -> Void
    let onDeleteToTrash: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: "clock.arrow.2.circlepath")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(item.isEnabled ? Color.indigo : Color.secondary)
                    .frame(width: 36, height: 36)
                    .background(
                        (item.isEnabled ? Color.indigo : Color.secondary).opacity(0.14),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(item.displayName)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(item.isEnabled ? .primary : .secondary)
                            .lineLimit(1)

                        badgeView(text: "Launchd", color: .indigo)
                        badgeView(text: item.domain.localizedName, color: .blue)

                        if item.isBrokenOrphan {
                            badgeView(text: NSLocalizedString("Target Missing", comment: ""), color: .red)
                        } else if !item.isEnabled {
                            badgeView(text: NSLocalizedString("Disabled", comment: ""), color: .orange)
                        } else {
                            badgeView(text: NSLocalizedString("Enabled", comment: ""), color: .green)
                        }
                    }

                    if let sched = item.scheduleSummary {
                        Text(sched)
                            .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(item.isEnabled ? .primary : .secondary)
                    }

                    Text(item.label)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .help(item.label)
                }

                Spacer(minLength: 8)

                HStack(spacing: 8) {
                    if item.isEnabled {
                        Button(action: onToggleEnable) {
                            Label(NSLocalizedString("Turn Off", comment: ""), systemImage: "pause.circle")
                                .font(.caption.weight(.medium))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isBusy)
                    } else {
                        Button(action: onToggleEnable) {
                            Label(NSLocalizedString("Restore", comment: ""), systemImage: "arrow.counterclockwise")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.green)
                        .controlSize(.small)
                        .disabled(isBusy)
                    }

                    if item.domain.canDeleteFile {
                        Button(role: .destructive, action: onDeleteToTrash) {
                            Image(systemName: "trash")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.red)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isBusy)
                        .help(NSLocalizedString("Delete and move to backup trash", comment: ""))
                    }
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 5) {
                FileLocationBadgeRow(
                    iconName: "doc.text",
                    roleLabel: NSLocalizedString("Plist:", comment: ""),
                    path: item.configPath,
                    exists: item.isEnabled ? FileManager.default.fileExists(atPath: item.configPath) : true
                )
                if let execPath = item.executablePath, !execPath.isEmpty {
                    FileLocationBadgeRow(
                        iconName: "terminal",
                        roleLabel: NSLocalizedString("Target:", comment: ""),
                        path: execPath,
                        exists: item.executableExists
                    )
                }
            }
        }
        .padding(12)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
        )
    }

    private func badgeView(text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .bold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.16), in: Capsule())
            .foregroundStyle(color)
            .fixedSize()
    }
}

struct CrontabScheduleRowCard: View {
    let item: CrontabScheduleItem
    let isBusy: Bool
    let onToggleEnable: () -> Void
    let onDeleteToTrash: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: "terminal.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(item.isEnabled ? Color.teal : Color.secondary)
                    .frame(width: 36, height: 36)
                    .background(
                        (item.isEnabled ? Color.teal : Color.secondary).opacity(0.14),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(item.humanScheduleSummary)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(item.isEnabled ? .primary : .secondary)
                            .lineLimit(1)

                        badgeView(text: "Crontab", color: .teal)

                        if item.isSystemReadOnly {
                            badgeView(text: NSLocalizedString("System", comment: ""), color: .purple)
                        }

                        badgeView(
                            text: item.isEnabled
                                ? NSLocalizedString("Enabled", comment: "")
                                : NSLocalizedString("Disabled", comment: ""),
                            color: item.isEnabled ? .green : .orange
                        )
                    }

                    Text(item.command)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(item.isEnabled ? .primary : .secondary)
                        .lineLimit(2)
                        .help(item.command)
                }

                Spacer(minLength: 8)

                if !item.isSystemReadOnly {
                    HStack(spacing: 8) {
                        if item.isEnabled {
                            Button(action: onToggleEnable) {
                                Label(NSLocalizedString("Turn Off", comment: ""), systemImage: "pause.circle")
                                    .font(.caption.weight(.medium))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(isBusy)
                        } else {
                            Button(action: onToggleEnable) {
                                Label(NSLocalizedString("Restore", comment: ""), systemImage: "arrow.counterclockwise")
                                    .font(.caption.weight(.semibold))
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.green)
                            .controlSize(.small)
                            .disabled(isBusy)
                        }

                        Button(role: .destructive, action: onDeleteToTrash) {
                            Image(systemName: "trash")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.red)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isBusy)
                        .help(NSLocalizedString("Delete and move to backup trash", comment: ""))
                    }
                }
            }

            if item.scriptPath != nil || item.isSystemReadOnly {
                Divider()
                VStack(alignment: .leading, spacing: 5) {
                    if item.isSystemReadOnly {
                        FileLocationBadgeRow(
                            iconName: "doc.text",
                            roleLabel: NSLocalizedString("File:", comment: ""),
                            path: item.sourcePath,
                            exists: true
                        )
                    }
                    if let script = item.scriptPath {
                        FileLocationBadgeRow(
                            iconName: "terminal",
                            roleLabel: NSLocalizedString("Target:", comment: ""),
                            path: script,
                            exists: item.scriptExists
                        )
                    }
                }
            }
        }
        .padding(12)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
        )
    }

    private func badgeView(text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .bold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.16), in: Capsule())
            .foregroundStyle(color)
            .fixedSize()
    }
}

struct CrontabTrashRowView: View {
    let item: CrontabScheduleItem
    let isBusy: Bool
    let onRestore: () -> Void
    let onDeletePermanently: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "terminal")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                .background(Color.secondary.opacity(0.12), in: Circle())

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("Crontab")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.teal)
                    Text("·")
                        .foregroundStyle(.tertiary)
                    Text(item.humanScheduleSummary)
                        .font(.subheadline.weight(.medium))
                }
                Text(item.command)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help(item.command)
            }

            Spacer(minLength: 8)

            Button(action: onRestore) {
                Label(NSLocalizedString("Restore", comment: ""), systemImage: "arrow.uturn.backward")
                    .font(.caption.weight(.medium))
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(isBusy)

            Button(role: .destructive, action: onDeletePermanently) {
                Text(NSLocalizedString("Delete Forever", comment: ""))
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(isBusy)
        }
        .padding(10)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
