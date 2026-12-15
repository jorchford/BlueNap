//
//  PowerScheduleAddSheet.swift
//  Bluesnooze
//
//  Created on 2026-12-15.
//

import SwiftUI

enum NewScheduleTargetKind: String, CaseIterable, Identifiable {
    case powerPmset
    case crontab

    var id: String {
        rawValue
    }
}

struct PowerScheduleAddSheet: View {
    let onSavePower: (PowerEventType, PowerScheduleTrigger) -> Void
    let onSaveCron: (String, String) -> Void
    let onCancel: () -> Void

    @State private var targetKind: NewScheduleTargetKind = .powerPmset
    @State private var isRepeating = true
    @State private var eventType: PowerEventType = .wakeOrPowerOn
    @State private var weekdaysMask: Int = PowerScheduleTrigger.weekdaysOnlyMask
    @State private var repeatingTime: Date = {
        var comps = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        comps.hour = 8
        comps.minute = 30
        comps.second = 0
        return Calendar.current.date(from: comps) ?? Date()
    }()

    @State private var oneTimeDate = Date().addingTimeInterval(3600)
    @State private var cronExpression = "0 3 * * *"
    @State private var cronCommand = ""

    private var isSaveDisabled: Bool {
        switch targetKind {
        case .powerPmset:
            isRepeating && (weekdaysMask & PowerScheduleTrigger.allDaysMask) == 0
        case .crontab:
            cronExpression.trimmingCharacters(in: .whitespaces).isEmpty
                || cronCommand.trimmingCharacters(in: .whitespaces).isEmpty
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(NSLocalizedString("Add Scheduled Task", comment: ""))
                .font(.title3.weight(.bold))

            Picker(NSLocalizedString("Task Engine", comment: ""), selection: $targetKind) {
                Text(NSLocalizedString("Power Schedule (pmset)", comment: "")).tag(NewScheduleTargetKind.powerPmset)
                Text(NSLocalizedString("Crontab Script", comment: "")).tag(NewScheduleTargetKind.crontab)
            }
            .pickerStyle(.segmented)

            Divider()

            if targetKind == .powerPmset {
                powerFormView
            } else {
                cronFormView
            }

            Divider()

            HStack {
                Button(NSLocalizedString("Cancel", comment: ""), action: onCancel)
                    .keyboardShortcut(.cancelAction)

                Spacer()

                Button(NSLocalizedString("Save Schedule", comment: ""), action: submit)
                    .buttonStyle(.borderedProminent)
                    .disabled(isSaveDisabled)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 460)
    }

    private var powerFormView: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker(NSLocalizedString("Schedule Mode", comment: ""), selection: $isRepeating) {
                Text(NSLocalizedString("Repeating", comment: "")).tag(true)
                Text(NSLocalizedString("One-Time", comment: "")).tag(false)
            }
            .pickerStyle(.segmented)

            HStack {
                Text(NSLocalizedString("Power Action", comment: ""))
                    .font(.subheadline.weight(.medium))
                Spacer()
                Picker("", selection: $eventType) {
                    ForEach(PowerEventType.allCases) { type in
                        Label(type.localizedName, systemImage: type.iconName).tag(type)
                    }
                }
                .labelsHidden()
                .frame(width: 220)
            }

            if isRepeating {
                repeatingControlsView
            } else {
                oneTimeControlsView
            }
        }
    }

    private var cronFormView: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(NSLocalizedString("Cron Expression", comment: ""))
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    cronPresetButton("*/15 * * * *", title: NSLocalizedString("15m", comment: ""))
                    cronPresetButton("@hourly", title: NSLocalizedString("Hourly", comment: ""))
                    cronPresetButton("0 3 * * *", title: "03:00")
                    cronPresetButton("0 9 * * 1-5", title: NSLocalizedString("Weekdays", comment: ""))
                }

                TextField("0 3 * * *", text: $cronExpression)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(NSLocalizedString("Shell Command / Script Path", comment: ""))
                    .font(.subheadline.weight(.medium))
                TextField("/usr/local/bin/backup.sh --quiet", text: $cronCommand)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
            }

            Text(
                NSLocalizedString(
                    "Writes directly to your user crontab (`crontab -l`). Supports 5-field expressions and @hourly/@daily/@reboot.",
                    comment: ""
                )
            )
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
    }

    private var repeatingControlsView: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(NSLocalizedString("Execution Time", comment: ""))
                    .font(.subheadline.weight(.medium))
                Spacer()
                DatePicker("", selection: $repeatingTime, displayedComponents: .hourAndMinute)
                    .labelsHidden()
                    .datePickerStyle(.stepperField)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(NSLocalizedString("Repeat Days", comment: ""))
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    presetButton(title: NSLocalizedString("Every Day", comment: ""), mask: PowerScheduleTrigger.allDaysMask)
                    presetButton(title: NSLocalizedString("Weekdays", comment: ""), mask: PowerScheduleTrigger.weekdaysOnlyMask)
                    presetButton(title: NSLocalizedString("Weekends", comment: ""), mask: PowerScheduleTrigger.weekendsOnlyMask)
                }

                HStack(spacing: 6) {
                    ForEach(PowerScheduleTrigger.weekdayBits, id: \.bit) { entry in
                        let isSelected = (weekdaysMask & entry.bit) != 0
                        Button {
                            if isSelected {
                                weekdaysMask &= ~entry.bit
                            } else {
                                weekdaysMask |= entry.bit
                            }
                        } label: {
                            Text(NSLocalizedString(entry.shortKey, comment: ""))
                                .font(.caption.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                                .background(
                                    isSelected ? Color.accentColor : Color.secondary.opacity(0.14),
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                )
                                .foregroundStyle(isSelected ? Color.white : Color.primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var oneTimeControlsView: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(NSLocalizedString("Scheduled Date & Time", comment: ""))
                    .font(.subheadline.weight(.medium))
                Spacer()
                DatePicker(
                    "",
                    selection: $oneTimeDate,
                    in: Date().addingTimeInterval(30)...,
                    displayedComponents: [.date, .hourAndMinute]
                )
                .labelsHidden()
            }
            Text(
                NSLocalizedString(
                    "Registers a one-time hardware RTC power event via macOS pmset. Requires administrator authorization.",
                    comment: ""
                )
            )
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
    }

    private func presetButton(title: String, mask: Int) -> some View {
        Button(title) { weekdaysMask = mask }
            .buttonStyle(.bordered)
            .controlSize(.mini)
    }

    private func cronPresetButton(_ expr: String, title: String) -> some View {
        Button(title) { cronExpression = expr }
            .buttonStyle(.bordered)
            .controlSize(.mini)
    }

    private func submit() {
        switch targetKind {
        case .powerPmset:
            if isRepeating {
                let comps = Calendar.current.dateComponents([.hour, .minute], from: repeatingTime)
                let minutes = (comps.hour ?? 8) * 60 + (comps.minute ?? 0)
                let safeMask = (weekdaysMask & PowerScheduleTrigger.allDaysMask) == 0
                    ? PowerScheduleTrigger.allDaysMask
                    : (weekdaysMask & PowerScheduleTrigger.allDaysMask)
                onSavePower(eventType, .repeating(weekdaysMask: safeMask, minutesFromMidnight: minutes))
            } else {
                let normalized = Date(timeIntervalSince1970: floor(oneTimeDate.timeIntervalSince1970))
                onSavePower(eventType, .oneTime(date: normalized))
            }
        case .crontab:
            onSaveCron(cronExpression, cronCommand)
        }
    }
}
