//
//  StartupRowViews.swift
//  Bluesnooze
//
//  Created on 2026-12-15.
//

import SwiftUI

struct StartupItemRowCard: View {
    let item: StartupProgramItem
    let isBusy: Bool
    let onToggleEnable: () -> Void
    let onDeleteToTrash: () -> Void

    private var iconSymbolName: String {
        if item.isBrokenOrphan {
            return "exclamationmark.triangle.fill"
        }
        switch item.domain {
        case .userAgent: return "person.crop.circle.badge.checkmark"
        case .systemAgent: return "gearshape.2.fill"
        case .systemDaemon: return "server.rack"
        case .appEmbedded: return "app.badge.fill"
        }
    }

    private var domainColor: Color {
        if item.isBrokenOrphan {
            return .red
        }
        switch item.domain {
        case .userAgent: return .blue
        case .systemAgent: return .teal
        case .systemDaemon: return .purple
        case .appEmbedded: return .indigo
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: iconSymbolName)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(item.isEnabled || item.isBrokenOrphan ? domainColor : Color.secondary)
                    .frame(width: 34, height: 34)
                    .background(
                        (item.isEnabled || item.isBrokenOrphan ? domainColor : Color.secondary).opacity(0.14),
                        in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                    )

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(item.displayName)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(item.isEnabled ? .primary : .secondary)
                            .lineLimit(1)

                        badgeView(text: item.domain.localizedName, color: domainColor)
                        badgeView(text: item.triggerKind.localizedName, color: .secondary)
                        statusBadge
                    }

                    Text(item.label)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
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
                    iconName: item.domain == .appEmbedded ? "app.badge" : "doc.text",
                    roleLabel: item.domain == .appEmbedded
                        ? NSLocalizedString("Bundle:", comment: "")
                        : NSLocalizedString("Plist:", comment: ""),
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
                .strokeBorder(
                    item.isBrokenOrphan ? Color.red.opacity(0.35) : Color.primary.opacity(0.06),
                    lineWidth: 1
                )
        )
    }

    @ViewBuilder
    private var statusBadge: some View {
        if item.isBrokenOrphan {
            badgeView(text: NSLocalizedString("Target Missing", comment: ""), color: .red)
        } else if !item.isEnabled {
            badgeView(text: NSLocalizedString("Disabled", comment: ""), color: .orange)
        } else if let pid = item.runningPID {
            badgeView(text: "PID \(pid)", color: .green)
        } else {
            badgeView(text: NSLocalizedString("Enabled", comment: ""), color: .green)
        }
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

struct StartupTrashRowView: View {
    let item: StartupProgramItem
    let isBusy: Bool
    let onRestore: () -> Void
    let onDeletePermanently: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: "shippingbox")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .background(Color.secondary.opacity(0.12), in: Circle())

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(item.displayName)
                            .font(.subheadline.weight(.medium))
                        Text("·")
                            .foregroundStyle(.tertiary)
                        Text(item.domain.localizedName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text(FileRevealHelper.displayPath(item.configPath))
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(item.configPath)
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
        }
        .padding(10)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
