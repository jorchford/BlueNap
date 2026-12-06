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

    private var centralManager: CBCentralManager?
    private var cachedLEPeripheralIDs: [String: UUID] = [:]
    private var activeLEPeripherals: [UUID: CBPeripheral] = [:]
    private var pendingLEDisconnectIDs: Set<UUID> = []
    private var pendingLEReconnectIDs: Set<UUID> = []
    private var sleepConnectNotification: IOBluetoothUserNotification?
    private var sleepGuardHandler: ((String) -> Void)?

    override private init() {
        super.init()
        _ = ensureCentralManager()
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

        let devices = paired.compactMap { device -> BluetoothDeviceInfo? in
            guard let address = device.addressString, !address.isEmpty else { return nil }
            let name = device.nameOrAddress ?? "Unknown Device"
            let lowerName = name.lowercased()
            let major = Int(device.deviceClassMajor)
            let minor = Int(device.deviceClassMinor)
            let category = determineCategory(major: major, minor: minor, lowerName: lowerName)
            let isInput = (category == .input)

            // CRITICAL SAFETY RULE:
            // Core input devices (mice, trackpads, keyboards) are hidden unless explicitly opted in.
            if isInput, !includeInputDevices {
                return nil
            }

            return BluetoothDeviceInfo(
                id: address,
                name: name,
                address: address,
                isConnected: device.isConnected(),
                isPaired: device.isPaired(),
                category: category,
                isInputDevice: isInput
            )
        }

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

    /// Check connection status for a specific device address
    func isDeviceConnected(address: String) -> Bool {
        findDevice(address: address)?.isConnected() ?? false
    }

    /// Determine whether a device should be re-armed/reconnected on wake without blocking the main thread
    func shouldAutoReconnectOnWake(address: String) -> Bool {
        let key = Preferences.normalizedBluetoothAddress(address)
        if cachedLEPeripheralIDs[key] != nil {
            return true
        }
        guard let device = findDevice(address: address) else { return true }
        let lowerName = (device.nameOrAddress ?? "").lowercased()
        let major = Int(device.deviceClassMajor)
        let minor = Int(device.deviceClassMinor)
        let category = determineCategory(major: major, minor: minor, lowerName: lowerName)
        return category != .remote && category != .input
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

        Log.bluetooth.info(
            "Disconnecting \(address, privacy: .public) [\(name, privacy: .public)] m:\(major)/\(minor) force:\(forceInputDevice)"
        )
        if device.isConnected() {
            // For BLE devices (especially BLE HID mice/remotes), IOBluetoothDevice.closeConnection()
            // clears DoNotAutoConnectBuiltInServices and causes bluetoothd to immediately reconnect.
            // Moreover, bluetoothd ignores cancelPeripheralConnection:options: unless the peripheral
            // is in this CBCentralManager session's connected map, so attach via connect() first (~0.4ms)
            // and then issue cancelPeripheralConnection:options: with Force + DoNotAutoConnectBuiltInServices.
            if let lePeripheral = findConnectedLEPeripheral(for: device) {
                cachedLEPeripheralIDs[Preferences.normalizedBluetoothAddress(address)] = lePeripheral.identifier
                if requestLEDoNotAutoConnectDisconnect(lePeripheral) {
                    return true
                }
            }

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

    /// Register an event-driven Bluetooth connect observer during system sleep to block immediate auto-reconnects
    func startSleepReconnectGuard(onDeviceConnected: @escaping (String) -> Void) {
        stopSleepReconnectGuard()
        sleepGuardHandler = onDeviceConnected
        sleepConnectNotification = IOBluetoothDevice.register(
            forConnectNotifications: self,
            selector: #selector(handleBluetoothDeviceConnected(_:device:))
        )
    }

    /// Unregister the sleep-time Bluetooth connect observer
    func stopSleepReconnectGuard() {
        sleepConnectNotification?.unregister()
        sleepConnectNotification = nil
        sleepGuardHandler = nil
        pendingLEDisconnectIDs.removeAll()
    }

    @objc nonisolated private func handleBluetoothDeviceConnected(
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
        let key = Preferences.normalizedBluetoothAddress(address)
        if let peripheralID = cachedLEPeripheralIDs[key] {
            let manager = ensureCentralManager()
            if manager.state == .poweredOn,
               let peripheral = manager.retrievePeripherals(withIdentifiers: [peripheralID]).first {
                Log.bluetooth.info(
                    "Re-arming LE connect: \(address, privacy: .public) [\(peripheralID.uuidString, privacy: .public)]"
                )
                pendingLEDisconnectIDs.remove(peripheralID)
                pendingLEReconnectIDs.insert(peripheralID)
                activeLEPeripherals[peripheralID] = peripheral
                manager.connect(peripheral, options: nil)
                cachedLEPeripheralIDs.removeValue(forKey: key)
                return true
            }
            cachedLEPeripheralIDs.removeValue(forKey: key)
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
                // Allow brief delay for connection handshake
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

    // MARK: - Classification Helpers

    private func findDevice(address: String) -> IOBluetoothDevice? {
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

// MARK: - CoreBluetooth LE HID Disconnect Helpers

extension BluetoothService: CBCentralManagerDelegate {
    @discardableResult
    private func ensureCentralManager() -> CBCentralManager {
        if let existing = centralManager {
            return existing
        }
        let manager = CBCentralManager(
            delegate: self,
            queue: .main,
            options: [CBCentralManagerOptionShowPowerAlertKey: false]
        )
        centralManager = manager
        return manager
    }

    private func findConnectedLEPeripheral(for device: IOBluetoothDevice) -> CBPeripheral? {
        let manager = ensureCentralManager()
        guard manager.state == .poweredOn else { return nil }

        let candidates = retrieveAllConnectedPeripherals(using: manager)
        let peerSelector = Selector(("peer"))
        if device.responds(to: peerSelector),
           let peer = device.perform(peerSelector)?.takeUnretainedValue() as? CBPeer,
           let exact = candidates.first(where: { $0.identifier == peer.identifier }) {
            return exact
        }

        let deviceName = (device.name ?? device.nameOrAddress ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !deviceName.isEmpty else { return nil }

        return candidates.first { peripheral in
            guard let peripheralName = peripheral.name?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                !peripheralName.isEmpty else {
                return false
            }
            return peripheralName.caseInsensitiveCompare(deviceName) == .orderedSame
        }
    }

    private func retrieveAllConnectedPeripherals(using manager: CBCentralManager) -> [CBPeripheral] {
        let allowAllSelector = Selector(("retrieveConnectedPeripheralsWithServices:allowAll:"))
        if manager.responds(to: allowAllSelector) {
            let imp = manager.method(for: allowAllSelector)
            typealias RetrieveFn = @convention(c) (AnyObject, Selector, [CBUUID], Bool) -> [CBPeripheral]
            let fn = unsafeBitCast(imp, to: RetrieveFn.self)
            return fn(manager, allowAllSelector, [], true)
        }
        return manager.retrieveConnectedPeripherals(
            withServices: [CBUUID(string: "1812"), CBUUID(string: "180F"), CBUUID(string: "180A")]
        )
    }

    private func requestLEDoNotAutoConnectDisconnect(_ peripheral: CBPeripheral) -> Bool {
        let manager = ensureCentralManager()
        guard manager.state == .poweredOn else { return false }

        let peripheralID = peripheral.identifier
        activeLEPeripherals[peripheralID] = peripheral
        pendingLEReconnectIDs.remove(peripheralID)

        if peripheral.state == .connected {
            pendingLEDisconnectIDs.remove(peripheralID)
            return cancelLEPeripheralConnection(peripheral)
        }

        // Attach to the already-connected system peripheral first so bluetoothd registers it
        // in this client session's connected map, then force-disconnect inside didConnect (~0.4ms).
        pendingLEDisconnectIDs.insert(peripheralID)
        Log.bluetooth.info(
            "Attaching LE session before DoNotAutoConnect disconnect [uuid: \(peripheralID.uuidString, privacy: .public)]"
        )
        manager.connect(peripheral, options: nil)
        return true
    }

    private func cancelLEPeripheralConnection(_ peripheral: CBPeripheral) -> Bool {
        let manager = ensureCentralManager()
        guard manager.state == .poweredOn else { return false }

        let cancelWithOptions = Selector(("cancelPeripheralConnection:options:"))
        if manager.responds(to: cancelWithOptions) {
            let imp = manager.method(for: cancelWithOptions)
            typealias CancelFn = @convention(c) (AnyObject, Selector, CBPeripheral, NSDictionary) -> Void
            let fn = unsafeBitCast(imp, to: CancelFn.self)
            let options: NSDictionary = [
                "kCBCancelConnectOptionForce": true,
                "kCBCancelConnectOptionDoNotAutoConnectBuiltInServices": true
            ]
            fn(manager, cancelWithOptions, peripheral, options)
            Log.bluetooth.info(
                "Requested CoreBluetooth DoNotAutoConnect disconnect [uuid: \(peripheral.identifier.uuidString, privacy: .public)]"
            )
            return true
        }

        manager.cancelPeripheralConnection(peripheral)
        return true
    }

    private func handleLEPeripheralDidConnect(identifier: UUID, name: String) {
        guard let peripheral = activeLEPeripherals[identifier] else { return }
        if pendingLEDisconnectIDs.remove(identifier) != nil {
            Log.bluetooth.info(
                "LE session attached for \(name, privacy: .public) [\(identifier.uuidString, privacy: .public)]; firing force disconnect"
            )
            _ = cancelLEPeripheralConnection(peripheral)
        } else if pendingLEReconnectIDs.remove(identifier) != nil {
            Log.bluetooth.info(
                "LE peripheral reconnected on wake: \(name, privacy: .public) [\(identifier.uuidString, privacy: .public)]"
            )
            // Release BlueNap's client reference without forcing a system disconnect
            ensureCentralManager().cancelPeripheralConnection(peripheral)
            activeLEPeripherals.removeValue(forKey: identifier)
        }
    }

    private func clearLEPeripheralState(identifier: UUID, name: String, event: String, errorDescription: String?) {
        pendingLEDisconnectIDs.remove(identifier)
        pendingLEReconnectIDs.remove(identifier)
        activeLEPeripherals.removeValue(forKey: identifier)
        let err = errorDescription ?? "none"
        let uid = identifier.uuidString
        Log.bluetooth.info(
            "LE \(event, privacy: .public): \(name, privacy: .public) [\(uid, privacy: .public)] err:\(err, privacy: .public)"
        )
    }

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let rawState = central.state.rawValue
        MainActor.assumeIsolated {
            Log.bluetooth.debug("CoreBluetooth central state: \(rawState)")
            if rawState != CBManagerState.poweredOn.rawValue {
                pendingLEDisconnectIDs.removeAll()
                pendingLEReconnectIDs.removeAll()
                activeLEPeripherals.removeAll()
            }
        }
    }

    nonisolated func centralManager(_: CBCentralManager, didConnect peripheral: CBPeripheral) {
        let id = peripheral.identifier
        let name = peripheral.name ?? ""
        MainActor.assumeIsolated { handleLEPeripheralDidConnect(identifier: id, name: name) }
    }

    nonisolated func centralManager(_: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        let id = peripheral.identifier
        let name = peripheral.name ?? ""
        let err = error?.localizedDescription
        MainActor.assumeIsolated { clearLEPeripheralState(identifier: id, name: name, event: "disconnected", errorDescription: err) }
    }

    nonisolated func centralManager(_: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        let id = peripheral.identifier
        let name = peripheral.name ?? ""
        let err = error?.localizedDescription
        MainActor.assumeIsolated { clearLEPeripheralState(identifier: id, name: name, event: "attach failed", errorDescription: err) }
    }
}
