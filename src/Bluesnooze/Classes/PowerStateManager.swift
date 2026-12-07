//
//  PowerStateManager.swift
//  Bluesnooze
//
//  Created on 2026-10-18.
//

import Foundation
import os

@MainActor
final class PowerStateManager {
    static let shared = PowerStateManager()

    private enum StateKeys {
        static let isSystemSleeping = "PowerState.isSystemSleeping"
        static let prevBluetoothState = "PowerState.prevBluetoothState"
        static let prevWifiState = "PowerState.prevWifiState"
        static let prevConnectedDevices = "PowerState.prevConnectedDevices"
    }

    // MARK: - Internal State

    private(set) var isSystemSleeping: Bool = false {
        didSet { UserDefaults.standard.set(isSystemSleeping, forKey: StateKeys.isSystemSleeping) }
    }

    private(set) var prevBluetoothState: Bool = true {
        didSet { UserDefaults.standard.set(prevBluetoothState, forKey: StateKeys.prevBluetoothState) }
    }

    private(set) var prevWifiState: Bool = false {
        didSet { UserDefaults.standard.set(prevWifiState, forKey: StateKeys.prevWifiState) }
    }

    private(set) var prevConnectedDevices: [String: Bool] = [:] {
        didSet { UserDefaults.standard.set(prevConnectedDevices, forKey: StateKeys.prevConnectedDevices) }
    }

    private var lastWakeTimestamp: Date = .distantPast
    private let wakeDebounceInterval: TimeInterval = 1.0
    private var sleepDisconnectBurstTimestamps: [String: [Date]] = [:]
    private var lastSleepDisconnectTimestamps: [String: Date] = [:]
    private let sleepBurstWindow: TimeInterval = 5.0
    private let maxSleepBurstDisconnects = 8
    private let sleepDisconnectCooldown: TimeInterval = 0.12

    private let preferences: Preferences
    private let bluetoothService: BluetoothService
    private let wifiService: WiFiService
    private let appState: AppState

    init(
        preferences: Preferences = .shared,
        bluetoothService: BluetoothService = .shared,
        wifiService: WiFiService = .shared,
        appState: AppState = .shared
    ) {
        self.preferences = preferences
        self.bluetoothService = bluetoothService
        self.wifiService = wifiService
        self.appState = appState

        let defaults = UserDefaults.standard
        isSystemSleeping = defaults.bool(forKey: StateKeys.isSystemSleeping)
        if defaults.object(forKey: StateKeys.prevBluetoothState) != nil {
            prevBluetoothState = defaults.bool(forKey: StateKeys.prevBluetoothState)
        }
        prevWifiState = defaults.bool(forKey: StateKeys.prevWifiState)
        if let saved = defaults.dictionary(forKey: StateKeys.prevConnectedDevices) as? [String: Bool] {
            prevConnectedDevices = saved
        }
    }

    // MARK: - Power Down (Sleep / Power Off)

    /// Synchronously handles the sleep transition before the kernel suspends
    func handlePowerDown() {
        Log.power.notice("Power down / sleep sequence initiated")

        // 1. Capture current hardware states before modifying
        let currentBtOn = bluetoothService.isPowerOn()
        let currentWifiOn = wifiService.isPowerOn() ?? false
        prevBluetoothState = currentBtOn
        prevWifiState = currentWifiOn

        var connectedStates: [String: Bool] = [:]
        if preferences.disconnectDevicesOnSleep {
            let targets = preferences.bluetoothDevicesToDisconnect
            for addr in targets {
                let isConn = bluetoothService.isDeviceConnected(address: addr)
                connectedStates[addr] = isConn
            }
        }
        prevConnectedDevices = connectedStates

        Log.power.info("Saved hardware states - Bluetooth: \(currentBtOn), Wi-Fi: \(currentWifiOn)")

        // 2. Execute configured sleep actions
        var disconnectedCount = 0
        if preferences.disableBluetoothOnSleep {
            // Safety guard: If an active Bluetooth mouse/keyboard is connected, warn in logs
            if bluetoothService.hasConnectedInputDevice() {
                Log.power.warning("Notice: Bluetooth input device connected while disabling Bluetooth on sleep")
            }
            bluetoothService.cancelAllPendingWakeReconnects()
            appState.status = .transitioning(message: "Turning off Bluetooth...")
            bluetoothService.setPower(on: false)
            appState.status = .snoozing(devicesCount: 0)
        } else if preferences.disconnectDevicesOnSleep {
            let targets = preferences.bluetoothDevicesToDisconnect
            let forceInput = preferences.allowDisconnectingInputDevices
            appState.status = .transitioning(message: "Disconnecting accessories...")
            bluetoothService.cancelPendingWakeReconnects(for: targets)
            for addr in targets {
                let wasConnected = connectedStates[addr] ?? false
                if wasConnected {
                    bluetoothService.disconnectDevice(address: addr, forceInputDevice: forceInput)
                    disconnectedCount += 1
                }
            }
            sleepDisconnectBurstTimestamps.removeAll()
            lastSleepDisconnectTimestamps.removeAll()
            startSleepReconnectGuardIfNeeded()
            appState.status = .snoozing(devicesCount: disconnectedCount)
        }

        if preferences.disableWifiOnSleep {
            wifiService.setPower(on: false)
        }

        // 3. Mark system as sleeping
        isSystemSleeping = true
        appState.isBluetoothHardwareOn = !preferences.disableBluetoothOnSleep && currentBtOn
        appState.isWifiHardwareOn = !preferences.disableWifiOnSleep && currentWifiOn
    }

    // MARK: - User Wake / Screen Unlock

    func handleUserWake(source: String) {
        let now = Date()
        guard now.timeIntervalSince(lastWakeTimestamp) > wakeDebounceInterval else {
            Log.power.debug("Debouncing wake trigger from \(source, privacy: .public)")
            return
        }

        // Only restore states if the system was actively in sleep mode.
        guard isSystemSleeping else {
            Log.power.debug("Wake event from \(source, privacy: .public) received, but not sleeping. Ignoring.")
            return
        }

        Log.power.notice("User wake validated via \(source, privacy: .public). Restoring network states.")
        lastWakeTimestamp = now
        isSystemSleeping = false
        bluetoothService.stopSleepReconnectGuard()
        sleepDisconnectBurstTimestamps.removeAll()
        lastSleepDisconnectTimestamps.removeAll()

        appState.status = .transitioning(message: "Restoring connections...")

        // 1. Immediately restore hardware power states (allows Bluetooth mice/keyboards to reconnect instantly)
        restoreBluetoothPowerState()
        restoreWifiPowerState()

        // 2. Reconnect accessories asynchronously if selective disconnect was used
        Task { @MainActor in
            await reconnectAccessoriesIfNeeded()
            appState.status = .active
            appState.refreshHardwareStates()
        }
    }

    private func restoreBluetoothPowerState() {
        let btAction = preferences.bluetoothWakeAction
        switch btAction {
        case .enable:
            bluetoothService.setPower(on: true)
        case .restore:
            if prevBluetoothState {
                bluetoothService.setPower(on: true)
            }
        case .nothing:
            break
        }
    }

    private func restoreWifiPowerState() {
        let wifiAction = preferences.wifiWakeAction
        switch wifiAction {
        case .enable:
            wifiService.setPower(on: true)
        case .restore:
            if prevWifiState {
                wifiService.setPower(on: true)
            }
        case .nothing:
            break
        }
    }

    private func startSleepReconnectGuardIfNeeded() {
        let targets = preferences.bluetoothDevicesToDisconnect
        guard preferences.disconnectDevicesOnSleep, !targets.isEmpty else {
            bluetoothService.stopSleepReconnectGuard()
            return
        }

        bluetoothService.startSleepReconnectGuard(targetAddresses: targets) { [weak self] address in
            guard let self else { return }
            handleDeviceConnectedDuringSleep(address: address)
        }

        // Verify shortly after sleep initiation in case a BLE/HID device rebounds during transition
        let forceInput = preferences.allowDisconnectingInputDevices
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self, isSystemSleeping, preferences.disconnectDevicesOnSleep else { return }
            for addr in targets where bluetoothService.isDeviceConnected(address: addr) {
                Log.power.info("Post-sleep check: \(addr, privacy: .public) still connected; disconnecting again")
                bluetoothService.disconnectDevice(address: addr, forceInputDevice: forceInput)
            }
        }
    }

    private func handleDeviceConnectedDuringSleep(address: String) {
        guard isSystemSleeping,
              preferences.disconnectDevicesOnSleep,
              preferences.isDeviceMarkedForDisconnect(address: address),
              bluetoothService.isDeviceConnected(address: address) else {
            return
        }

        let key = Preferences.normalizedBluetoothAddress(address)
        let now = Date()
        if let lastTime = lastSleepDisconnectTimestamps[key],
           now.timeIntervalSince(lastTime) < sleepDisconnectCooldown {
            return
        }

        let burstWindow = sleepBurstWindow
        var recent = (sleepDisconnectBurstTimestamps[key] ?? []).filter {
            now.timeIntervalSince($0) < burstWindow
        }
        guard recent.count < maxSleepBurstDisconnects else {
            sleepDisconnectBurstTimestamps[key] = recent
            let count = recent.count
            Log.power.warning(
                "Throttling rapid sleep reconnect burst for \(address, privacy: .public) (\(count) in \(burstWindow)s)"
            )
            return
        }
        recent.append(now)
        sleepDisconnectBurstTimestamps[key] = recent
        lastSleepDisconnectTimestamps[key] = now

        let forceInput = preferences.allowDisconnectingInputDevices
        Log.power.notice("Device \(address, privacy: .public) reconnected during sleep; disconnecting to prevent wake")
        bluetoothService.disconnectDevice(address: address, forceInputDevice: forceInput)
    }

    private func reconnectAccessoriesIfNeeded() async {
        // Allow controller a brief moment to stabilize
        try? await Task.sleep(nanoseconds: 400_000_000)

        // Always re-arm any LE peripherals previously disconnected with DoNotAutoConnect
        // (and self-heal any paired HID peripherals still carrying the DoNotAutoConnect tag),
        // regardless of wake action, prior connection snapshot, or current sleep mode.
        bluetoothService.rearmAllPendingLEDevicesOnWake()

        guard preferences.disconnectDevicesOnSleep else { return }

        for address in preferences.bluetoothDevicesToDisconnect {
            if bluetoothService.needsLEWakeRearm(address: address) {
                continue
            }
            guard bluetoothService.shouldAutoReconnectOnWake(address: address) else { continue }
            let wasConnected = prevConnectedDevices[address] ?? false
            if preferences.bluetoothWakeAction == .enable || wasConnected {
                await bluetoothService.connectDevice(address: address, maxRetries: 2)
            }
        }
    }

    // MARK: - Testing Hooks

    #if DEBUG
        func resetForTesting(sleeping: Bool, prevBT: Bool, prevWifi: Bool) {
            isSystemSleeping = sleeping
            prevBluetoothState = prevBT
            prevWifiState = prevWifi
            lastWakeTimestamp = Date.distantPast
        }
    #endif
}
