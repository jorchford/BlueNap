//
//  BluetoothService.swift
//  Bluesnooze
//
//  Created on 2026-10-20.
//

import CoreBluetooth
import Foundation
import IOBluetooth
import os

@MainActor
final class BluetoothService: NSObject {
    static let shared = BluetoothService()

    private static let cachedUUIDsDefaultsKey = "Bluetooth.cachedLEPeripheralUUIDs"
    static let wakeRearmDefaultsKey = "Bluetooth.leWakeRearmAddresses"

    var centralManager: CBCentralManager?
    var cachedLEPeripheralIDs: [String: UUID] = [:]
    var leAddressByPeripheralID: [UUID: String] = [:]
    var knownLEPeripheralsByID: [UUID: CBPeripheral] = [:]
    var leWakeRearmAddresses: Set<String> = []
    var leWakeRearmReleaseTasks: [UUID: Task<Void, Never>] = [:]
    var activeLEPeripherals: [UUID: CBPeripheral] = [:]
    var pendingLEDisconnectIDs: Set<UUID> = []
    var pendingLEDisconnectSuppressAutoConnect: [UUID: Bool] = [:]
    var retriedLEDisconnectIDs: Set<UUID> = []
    var pendingLEReconnectIDs: Set<UUID> = []
    var recentLEConnectionEvents: [UUID: Date] = [:]
    var sleepTargetAddresses: [String] = []
    private var sleepConnectNotification: IOBluetoothUserNotification?
    var sleepGuardHandler: ((String) -> Void)?

    override private init() {
        super.init()
        loadPersistedLEMappings()
        loadPersistedLEWakeRearmAddresses()
        _ = ensureCentralManager()
    }

    func persistLEMappings() {
        let raw = cachedLEPeripheralIDs.mapValues(\.uuidString)
        UserDefaults.standard.set(raw, forKey: Self.cachedUUIDsDefaultsKey)
    }

    private func loadPersistedLEMappings() {
        guard let saved = UserDefaults.standard.dictionary(forKey: Self.cachedUUIDsDefaultsKey) as? [String: String] else {
            return
        }
        for (key, uuidString) in saved {
            if let uuid = UUID(uuidString: uuidString) {
                cachedLEPeripheralIDs[key] = uuid
                leAddressByPeripheralID[uuid] = key
            }
        }
    }

    /// Query current Bluetooth controller power state via IOBluetoothPreference
    func isPowerOn() -> Bool {
        IOBluetoothPreferenceGetControllerPowerState() != 0
    }

    /// Set Bluetooth controller power state immediately
    func setPower(on: Bool) {
        Log.bluetooth.notice("Setting Bluetooth controller power state: \(on, privacy: .public)")
        IOBluetoothPreferenceSetControllerPowerState(on ? 1 : 0)
    }

    /// Retrieve paired Bluetooth devices, optionally including protected HID/input devices
    func getPairedDevices(includeInputDevices: Bool = false) -> [BluetoothDeviceInfo] {
        guard let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] else {
            return []
        }

        var deduplicated: [String: BluetoothDeviceInfo] = [:]
        for device in paired {
            guard let address = device.addressString, !address.isEmpty else { continue }
            cacheLEIdentifierIfAvailable(for: device, address: address)
            let name = device.nameOrAddress ?? "Unknown Device"
            let lowerName = name.lowercased()
            let major = Int(device.deviceClassMajor)
            let minor = Int(device.deviceClassMinor)
            let category = determineCategory(major: major, minor: minor, lowerName: lowerName)
            let isInput = (category == .input)

            // CRITICAL SAFETY RULE:
            // Core input devices (mice, trackpads, keyboards) are hidden unless explicitly opted in.
            if isInput, !includeInputDevices {
                continue
            }

            let info = BluetoothDeviceInfo(
                id: address,
                name: name,
                address: address,
                isConnected: device.isConnected(),
                isPaired: device.isPaired(),
                category: category,
                isInputDevice: isInput
            )
            let key = Preferences.normalizedBluetoothAddress(address)
            if let existing = deduplicated[key] {
                if !existing.isConnected, info.isConnected {
                    deduplicated[key] = info
                }
            } else {
                deduplicated[key] = info
            }
        }

        let devices = Array(deduplicated.values)

        return devices.sorted { lhs, rhs in
            if lhs.isInputDevice != rhs.isInputDevice {
                return !lhs.isInputDevice
            }
            if lhs.isConnected != rhs.isConnected {
                return lhs.isConnected
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    /// Check connection status for a specific device address (both Classic IOBluetooth and LE CoreBluetooth)
    func isDeviceConnected(address: String) -> Bool {
        if findDevice(address: address)?.isConnected() == true {
            return true
        }
        return hasConnectedLEPeripheral(forAddress: address)
    }

    /// Determine whether a device should be re-armed/reconnected on wake without blocking the main thread
    func shouldAutoReconnectOnWake(address: String) -> Bool {
        let key = Preferences.normalizedBluetoothAddress(address)
        if leWakeRearmAddresses.contains(key) {
            return true
        }
        guard let device = findDevice(address: address) else { return true }
        let lowerName = (device.nameOrAddress ?? "").lowercased()
        let major = Int(device.deviceClassMajor)
        let minor = Int(device.deviceClassMinor)
        let category = determineCategory(major: major, minor: minor, lowerName: lowerName)
        return category != .remote && category != .input
    }

    /// Cancel any in-flight CoreBluetooth wake-rearm requests before entering a new sleep cycle
    func cancelPendingWakeReconnects(for addresses: [String]) {
        let manager = ensureCentralManager()
        for address in addresses {
            let key = Preferences.normalizedBluetoothAddress(address)
            guard let peripheralID = cachedLEPeripheralIDs[key] else {
                continue
            }
            leWakeRearmReleaseTasks.removeValue(forKey: peripheralID)?.cancel()
            guard pendingLEReconnectIDs.remove(peripheralID) != nil else {
                continue
            }
            if let peripheral = activeLEPeripherals.removeValue(forKey: peripheralID)
                ?? retrieveLEPeripheral(by: peripheralID, using: manager),
                manager.state == .poweredOn {
                manager.cancelPeripheralConnection(peripheral)
            }
        }
    }

    /// Cancel all in-flight CoreBluetooth wake-rearm requests before powering off Bluetooth
    func cancelAllPendingWakeReconnects() {
        let manager = ensureCentralManager()
        for task in leWakeRearmReleaseTasks.values {
            task.cancel()
        }
        leWakeRearmReleaseTasks.removeAll()
        let pendingIDs = pendingLEReconnectIDs
        pendingLEReconnectIDs.removeAll()
        guard manager.state == .poweredOn else { return }
        for peripheralID in pendingIDs {
            if let peripheral = activeLEPeripherals.removeValue(forKey: peripheralID)
                ?? retrieveLEPeripheral(by: peripheralID, using: manager) {
                manager.cancelPeripheralConnection(peripheral)
            }
        }
    }

    /// Disconnect a paired Bluetooth device safely with optional user-authorized HID/input override
    @discardableResult
    func disconnectDevice(address: String, forceInputDevice: Bool = false) -> Bool {
        guard let device = findDevice(address: address) else {
            Log.bluetooth.error("Invalid Bluetooth address for disconnect: \(address, privacy: .public)")
            return false
        }

        let name = device.nameOrAddress ?? "Unknown"
        let lowerName = name.lowercased()
        let major = Int(device.deviceClassMajor)
        let minor = Int(device.deviceClassMinor)
        let category = determineCategory(major: major, minor: minor, lowerName: lowerName)

        // Protect input devices unless user explicitly enabled disconnecting HID/input devices
        if category == .input, !forceInputDevice {
            Log.bluetooth.warning(
                "Safety guard: Refusing to disconnect input device: \(name, privacy: .public) (\(address, privacy: .public))"
            )
            return false
        }

        cacheLEIdentifierIfAvailable(for: device, address: address)
        Log.bluetooth.info(
            "Disconnecting \(address, privacy: .public) [\(name, privacy: .public)] m:\(major)/\(minor) force:\(forceInputDevice)"
        )

        // Check CoreBluetooth LE path first (handles DarkWake BLE links even before IOBluetooth shim updates).
        // Always pass DoNotAutoConnectBuiltInServices during sleep disconnect so BTLEServer cleanly steps aside
        // instead of reconnecting 5 times in a row and permanently stripping the HasBuiltinServices tag (strike #5).
        // Wake re-arm persists the validated CoreBluetooth UUID and reconnects on wake to clear DoNotAutoConnect.
        if let lePeripheral = findConnectedOrRecentLEPeripheral(for: device, address: address) {
            recordLEMapping(address: address, peripheralID: lePeripheral.identifier)
            markLEWakeRearmNeeded(address: address)
            if requestLEDisconnect(lePeripheral, suppressBuiltInAutoConnect: true) {
                return true
            }
        }

        if device.isConnected() {
            var status = device.closeConnection()
            Log.bluetooth.info("closeConnection for \(address, privacy: .public) returned: \(status)")
            if status != kIOReturnSuccess, device.isConnected() {
                status = device.closeConnection()
                Log.bluetooth.info("closeConnection retry for \(address, privacy: .public) returned: \(status)")
            }
            return status == kIOReturnSuccess || !device.isConnected()
        }
        return true
    }

    /// Register event-driven CoreBluetooth + IOBluetooth observers during sleep to block auto-reconnects
    func startSleepReconnectGuard(
        targetAddresses: [String],
        onDeviceConnected: @escaping (String) -> Void
    ) {
        stopSleepReconnectGuard()
        sleepTargetAddresses = targetAddresses
        sleepGuardHandler = onDeviceConnected
        registerLEConnectionEventsForSleepTargets()
        sleepConnectNotification = IOBluetoothDevice.register(
            forConnectNotifications: self,
            selector: #selector(handleBluetoothDeviceConnected(_:device:))
        )
    }

    /// Unregister sleep-time Bluetooth connect observers
    func stopSleepReconnectGuard() {
        sleepConnectNotification?.unregister()
        sleepConnectNotification = nil
        sleepGuardHandler = nil
        sleepTargetAddresses.removeAll()
        setLEConnectionEventOptions(for: [])
        cancelPendingLESleepAttachments()
        pendingLEDisconnectIDs.removeAll()
        pendingLEDisconnectSuppressAutoConnect.removeAll()
        retriedLEDisconnectIDs.removeAll()
        recentLEConnectionEvents.removeAll()
    }

    @objc private nonisolated func handleBluetoothDeviceConnected(
        _: IOBluetoothUserNotification?,
        device: IOBluetoothDevice?
    ) {
        guard let address = device?.addressString, !address.isEmpty else { return }
        Task { @MainActor [weak self] in
            self?.sleepGuardHandler?(address)
        }
    }

    /// Connect a paired Bluetooth device with async CoreBluetooth support for LE peripherals
    @discardableResult
    func connectDevice(address: String, maxRetries: Int = 2) async -> Bool {
        if needsLEWakeRearm(address: address) {
            return rearmLEDeviceOnWake(address: address)
        }

        guard let device = findDevice(address: address) else {
            Log.bluetooth.error("Invalid Bluetooth address for connect: \(address, privacy: .public)")
            return false
        }

        if device.isConnected() {
            return true
        }

        Log.bluetooth.info("Connecting \(address, privacy: .public) (\(device.nameOrAddress ?? "", privacy: .public))")

        for attempt in 1 ... maxRetries {
            let status = device.openConnection()
            if status == kIOReturnSuccess {
                Log.bluetooth.info("Successfully requested connection to \(address, privacy: .public)")
                try? await Task.sleep(nanoseconds: 300_000_000)
                if device.isConnected() {
                    return true
                }
            } else {
                Log.bluetooth.warning("openConnection attempt \(attempt) for \(address, privacy: .public) returned: \(status)")
                if attempt < maxRetries {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                }
            }
        }

        return device.isConnected()
    }

    /// Check if any Bluetooth input device (mouse, trackpad, keyboard) is currently connected
    func hasConnectedInputDevice() -> Bool {
        guard let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] else { return false }
        for device in paired {
            let name = (device.nameOrAddress ?? "").lowercased()
            let major = Int(device.deviceClassMajor)
            let minor = Int(device.deviceClassMinor)
            if !isRemoteDevice(major: major, minor: minor, lowerName: name),
               isInputDevice(major: major, minor: minor, lowerName: name),
               device.isConnected() {
                return true
            }
        }
        return false
    }
}

// MARK: - Classification Helpers

extension BluetoothService {
    func findDevice(address: String) -> IOBluetoothDevice? {
        if let direct = IOBluetoothDevice(addressString: address) {
            return direct
        }
        let target = Preferences.normalizedBluetoothAddress(address)
        guard let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] else { return nil }
        return paired.first { device in
            guard let addr = device.addressString else { return false }
            return Preferences.normalizedBluetoothAddress(addr) == target
        }
    }

    private func determineCategory(major: Int, minor: Int, lowerName: String) -> BluetoothDeviceCategory {
        if isAudioDevice(major: major, lowerName: lowerName) {
            return .audio
        }
        if isRemoteDevice(major: major, minor: minor, lowerName: lowerName) {
            return .remote
        }
        if isInputDevice(major: major, minor: minor, lowerName: lowerName) {
            return .input
        }
        if isPhoneDevice(major: major, lowerName: lowerName) {
            return .phone
        }
        if isComputerDevice(major: major, lowerName: lowerName) {
            return .computer
        }
        return .other
    }

    private func isAudioDevice(major: Int, lowerName: String) -> Bool {
        let keywords = ["airpod", "headphone", "earphone", "buds", "speaker", "soundbar", "bose", "sony", "wh-", "wf-"]
        return major == kBluetoothDeviceClassMajorAudio || keywords.contains(where: lowerName.contains)
    }

    private func isRemoteDevice(major: Int, minor: Int, lowerName: String) -> Bool {
        if isExplicitCoreInputName(lowerName) {
            return false
        }
        if ["rc001", "remote", "遥控"].contains(where: lowerName.contains) {
            return true
        }
        return major == kBluetoothDeviceClassMajorPeripheral &&
            (minor & 0x30) == 0 &&
            (minor & 0x0F) == kBluetoothDeviceClassMinorPeripheral2RemoteControl
    }

    private func isExplicitCoreInputName(_ lowerName: String) -> Bool {
        let keywords = [
            "mouse", "trackball", "trackpad", "keyboard", "pointer",
            "magic mouse", "magic keyboard", "ergo", "mx master", "logitech mx",
            "鼠标", "键盘", "触控板"
        ]
        return keywords.contains(where: lowerName.contains)
    }

    private func isInputDevice(major: Int, minor _: Int, lowerName: String) -> Bool {
        major == kBluetoothDeviceClassMajorPeripheral || isExplicitCoreInputName(lowerName)
    }

    private func isPhoneDevice(major: Int, lowerName: String) -> Bool {
        let keywords = ["iphone", "ipad", "galaxy", "pixel"]
        return major == kBluetoothDeviceClassMajorPhone || keywords.contains(where: lowerName.contains)
    }

    private func isComputerDevice(major: Int, lowerName: String) -> Bool {
        let keywords = ["macbook", "imac", "mac mini", "mac studio", "mac pro"]
        return major == kBluetoothDeviceClassMajorComputer || keywords.contains(where: lowerName.contains)
    }
}
