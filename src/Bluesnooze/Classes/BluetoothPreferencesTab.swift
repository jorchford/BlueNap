//
//  BluetoothPreferencesTab.swift
//  Bluesnooze
//
//  Created on 2026-10-20.
//

import SwiftUI

struct BluetoothPreferencesTab: View {
    @Bindable var preferences: Preferences
    @Bindable var appState: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            // Hardware Status Card
            liquidCard {
                HStack {
                    Image(systemName: "antenna.radiowaves.left.and.right")
                        .font(.title2)
                        .foregroundStyle(appState.isBluetoothHardwareOn ? Color.blue : Color.gray)
                        .frame(width: 36, height: 36)
                        .background(.ultraThinMaterial, in: Circle())

                    VStack(alignment: .leading, spacing: 2) {
                        Text(NSLocalizedString("Bluetooth Hardware", comment: ""))
                            .font(.headline)
                        Text(
                            appState.isBluetoothHardwareOn
                                ? NSLocalizedString("Powered On", comment: "")
                                : NSLocalizedString("Powered Off", comment: "")
                        )
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Button {
                        appState.refreshHardwareStates()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel(NSLocalizedString("Refresh Bluetooth devices", comment: ""))
                }
            }

            // Sleep Actions
            liquidCard {
                VStack(alignment: .leading, spacing: 14) {
                    Text(NSLocalizedString("When Mac Goes to Sleep", comment: ""))
                        .font(.headline)

                    Toggle(NSLocalizedString("Turn off Bluetooth completely", comment: ""), isOn: Binding(
                        get: { preferences.disableBluetoothOnSleep },
                        set: { isEnabled in
                            preferences.disableBluetoothOnSleep = isEnabled
                            if isEnabled {
                                preferences.disconnectDevicesOnSleep = false
                            }
                        }
                    ))

                    Toggle(NSLocalizedString("Disconnect selected accessories only", comment: ""), isOn: Binding(
                        get: { preferences.disconnectDevicesOnSleep },
                        set: { isEnabled in
                            preferences.disconnectDevicesOnSleep = isEnabled
                            if isEnabled {
                                preferences.disableBluetoothOnSleep = false
                            }
                        }
                    ))

                    Divider()
                        .padding(.vertical, 2)

                    pairedDevicesListView
                }
            }

            // Wake Actions
            liquidCard {
                VStack(alignment: .leading, spacing: 12) {
                    Text(NSLocalizedString("When Mac Wakes Up", comment: ""))
                        .font(.headline)

                    Picker(NSLocalizedString("Action on unlock:", comment: ""), selection: $preferences.bluetoothWakeAction) {
                        ForEach(WakeAction.allCases, id: \.self) { action in
                            Text(action.displayName).tag(action)
                        }
                    }
                    .pickerStyle(.radioGroup)
                }
            }
        }
        .onAppear {
            if CommandLine.arguments.contains("--demo") {
                preferences.disconnectDevicesOnSleep = true
                preferences.disableBluetoothOnSleep = false
                preferences.setDeviceMarkedForDisconnect(address: "A8-66-7F-3B-21-9C", disconnect: true)
            }
            appState.refreshHardwareStates()
            if appState.pairedDevices.isEmpty {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    if SettingsWindowController.shared.isWindowVisible, appState.pairedDevices.isEmpty {
                        appState.refreshHardwareStates()
                    }
                }
            }
        }
    }

    private var pairedDevicesListView: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(NSLocalizedString("Select Bluetooth devices to disconnect on sleep:", comment: ""))
                .font(.subheadline.bold())
                .foregroundStyle(.secondary)

            if appState.pairedDevices.isEmpty {
                Text(NSLocalizedString("No paired Bluetooth accessories detected.", comment: ""))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else {
                VStack(spacing: 8) {
                    ForEach(appState.pairedDevices) { device in
                        deviceRow(for: device)
                    }
                }
            }

            Toggle(isOn: Binding(
                get: { preferences.allowDisconnectingInputDevices },
                set: { enabled in
                    preferences.allowDisconnectingInputDevices = enabled
                    appState.refreshHardwareStates()
                }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(NSLocalizedString("Allow disconnecting HID / input devices", comment: ""))
                        .font(.caption.weight(.medium))
                    Text(
                        NSLocalizedString(
                            "Show protected HID peripherals (remotes, keyboards, mice) so you can force-disconnect them on sleep.",
                            comment: ""
                        )
                    )
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .padding(.top, 4)

            HStack(spacing: 6) {
                Image(systemName: preferences.allowDisconnectingInputDevices ? "exclamationmark.shield" : "checkmark.shield")
                    .font(.caption)
                    .foregroundStyle(preferences.allowDisconnectingInputDevices ? .orange : .blue)
                Text(
                    preferences.allowDisconnectingInputDevices
                        ? NSLocalizedString(
                            "HID override enabled: only explicitly selected input devices will disconnect on sleep.",
                            comment: ""
                        )
                        : NSLocalizedString(
                            "Mice, keyboards, and trackpads are automatically protected and will never be disconnected.",
                            comment: ""
                        )
                )
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            .padding(.top, 2)
        }
        .padding(.top, 4)
    }

    @ViewBuilder
    private func deviceRow(for device: BluetoothDeviceInfo) -> some View {
        let isMarked = preferences.isDeviceMarkedForDisconnect(address: device.address)
        VStack(alignment: .leading, spacing: 6) {
            deviceRowHeader(for: device)

            if isMarked, device.isInputDevice {
                inputDeviceWarningView
            }
        }
        .padding(10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onTapGesture {
            toggleDeviceSelection(for: device)
        }
    }

    private func toggleDeviceSelection(for device: BluetoothDeviceInfo) {
        let nextState = !preferences.isDeviceMarkedForDisconnect(address: device.address)
        preferences.setDeviceMarkedForDisconnect(address: device.address, disconnect: nextState)
        if nextState, !preferences.disconnectDevicesOnSleep {
            preferences.disconnectDevicesOnSleep = true
            preferences.disableBluetoothOnSleep = false
        }
    }

    private func deviceRowHeader(for device: BluetoothDeviceInfo) -> some View {
        HStack(spacing: 12) {
            Image(systemName: device.sfSymbolName)
                .font(.system(size: 16))
                .foregroundStyle(device.isConnected ? Color.blue : Color.secondary)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(device.name)
                        .font(.body.weight(.medium))
                    if device.isConnected {
                        Text(NSLocalizedString("Connected", comment: ""))
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.green.opacity(0.18), in: Capsule())
                            .foregroundStyle(Color.green)
                    }
                    if device.isInputDevice {
                        Text(NSLocalizedString("HID", comment: ""))
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.18), in: Capsule())
                            .foregroundStyle(Color.orange)
                    }
                }

                Text(device.address)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Toggle("", isOn: Binding(
                get: { preferences.isDeviceMarkedForDisconnect(address: device.address) },
                set: { newValue in
                    preferences.setDeviceMarkedForDisconnect(address: device.address, disconnect: newValue)
                    if newValue, !preferences.disconnectDevicesOnSleep {
                        preferences.disconnectDevicesOnSleep = true
                        preferences.disableBluetoothOnSleep = false
                    }
                }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
        }
    }

    private var inputDeviceWarningView: some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.yellow)
                .font(.caption)
            Text(NSLocalizedString("Disconnecting mouse or keyboard may prevent waking via Bluetooth.", comment: ""))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.leading, 6)
    }

    private func liquidCard(@ViewBuilder content: () -> some View) -> some View {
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
}
