//
//  PowerScheduleRowViews.swift
//  Bluesnooze
//
//  Created on 2026-12-15.
//

import SwiftUI

struct PowerScheduleRowCard: View {
    let item: PowerScheduleItem
    let isBusy: Bool
    let onToggleEnable: () -> Void
    let onDeleteToTrash: () -> Void

    private var accentColor: Color {
        guard item.state == .active else { return .secondary }
        switch item.eventType {
        case .wakeOrPowerOn, .powerOn:
            return .green
        case .wake:
            return .blue
        case .sleep:
            return .indigo
        case .shutdown:
            return .red
        case .restart:
            return .orange
        }
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: item.eventType.iconName)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(accentColor)
                .frame(width: 36, height: 36)
                .background(accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(item.eventType.localizedName)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(item.state == .disabled ? .secondary : .primary)

                    badgeView(
                        text: item.trigger.isRepeating
                            ? NSLocalizedString("Repeating", comment: "")
                            : NSLocalizedString("One-Time", comment: ""),
                        color: item.trigger.isRepeating ? .blue : .teal
                    )

                    if item.category == .systemBackground {
                        badgeView(text: NSLocalizedString("System", comment: ""), color: .purple)
                    }

                    if item.isHiddenUserInvisible {
                        badgeView(text: NSLocalizedString("User-Invisible", comment: ""), color: .pink)
                    }

                    statusBadge
                }

                Text(item.trigger.localizedScheduleSummary)
                    .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(item.state == .disabled ? .secondary : .primary)

                sourceCaptionView
            }

            Spacer(minLength: 8)

            HStack(spacing: 8) {
                if item.state == .active {
                    Button {
                        onToggleEnable()
                    } label: {
                        Label(NSLocalizedString("Turn Off", comment: ""), systemImage: "pause.circle")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isBusy)
                } else {
                    Button {
                        onToggleEnable()
                    } label: {
                        Label(NSLocalizedString("Restore", comment: ""), systemImage: "arrow.counterclockwise")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                    .controlSize(.small)
                    .disabled(isBusy)
                }

                Button(role: .destructive) {
                    onDeleteToTrash()
                } label: {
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
        .padding(12)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
        )
    }

    @ViewBuilder
    private var statusBadge: some View {
        if item.state == .disabled {
            badgeView(text: NSLocalizedString("Disabled", comment: ""), color: .orange)
        } else if item.trigger.isExpired() {
            badgeView(text: NSLocalizedString("Expired", comment: ""), color: .gray)
        } else {
            badgeView(text: NSLocalizedString("Enabled", comment: ""), color: .green)
        }
    }

    @ViewBuilder
    private var sourceCaptionView: some View {
        let raw = item.scheduledBy.trimmingCharacters(in: .whitespacesAndNewlines)
        VStack(alignment: .leading, spacing: 2) {
            Text(item.friendlySourceTitle)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            if let reason = item.wakeReasonExplanation {
                Text(reason)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            if !raw.isEmpty, raw != "pmset", raw != item.friendlySourceTitle {
                Text(raw)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(raw)
            }
        }
    }

    private func badgeView(text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .bold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.16), in: Capsule())
            .foregroundStyle(color)
    }
}

struct PowerScheduleTrashRowView: View {
    let item: PowerScheduleItem
    let isBusy: Bool
    let onRestore: () -> Void
    let onDeletePermanently: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: item.eventType.iconName)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                .background(Color.secondary.opacity(0.12), in: Circle())

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.eventType.localizedName)
                        .font(.subheadline.weight(.medium))
                    Text("·")
                        .foregroundStyle(.tertiary)
                    Text(item.trigger.localizedScheduleSummary)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                Text(item.friendlySourceTitle)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .help(item.scheduledBy)
            }

            Spacer(minLength: 8)

            Button {
                onRestore()
            } label: {
                Label(NSLocalizedString("Restore", comment: ""), systemImage: "arrow.uturn.backward")
                    .font(.caption.weight(.medium))
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(isBusy)

            Button(role: .destructive) {
                onDeletePermanently()
            } label: {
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
