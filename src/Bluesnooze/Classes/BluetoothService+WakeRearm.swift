//
//  BluetoothService+WakeRearm.swift
//  Bluesnooze
//
//  Created on 2026-12-06.
//

import CoreBluetooth
import Foundation
import IOBluetooth
import os

// MARK: - CoreBluetooth LE Wake Re-Arm & Self-Healing Recovery

extension BluetoothService {
    private static let wakeRearmMinHoldDuration: UInt64 = 1_200_000_000
    private static let wakeRearmPollInterval: UInt64 = 250_000_000
    private static let wakeRearmMaxPollAttempts = 6

    func loadPersistedLEWakeRearmAddresses() {
        guard let saved = UserDefaults.standard.stringArray(forKey: Self.wakeRearmDefaultsKey) else {
            return
        }
        leWakeRearmAddresses = Set(saved.map(Preferences.normalizedBluetoothAddress))
    }

    private func persistLEWakeRearmAddresses() {
        UserDefaults.standard.set(Array(leWakeRearmAddresses).sorted(), forKey: Self.wakeRearmDefaultsKey)
    }

    func needsLEWakeRearm(address: String) -> Bool {
        leWakeRearmAddresses.contains(Preferences.normalizedBluetoothAddress(address))
    }

    func markLEWakeRearmNeeded(address: String) {
        let key = Preferences.normalizedBluetoothAddress(address)
        if leWakeRearmAddresses.insert(key).inserted {
            persistLEWakeRearmAddresses()
        }
    }

    func clearLEWakeRearmNeeded(address: String) {
        let key = Preferences.normalizedBluetoothAddress(address)
        if leWakeRearmAddresses.remove(key) != nil {
            persistLEWakeRearmAddresses()
        }
    }

    func cancelPendingLESleepAttachments() {
        guard let manager = centralManager, manager.state == .poweredOn else { return }
        for peripheralID in pendingLEDisconnectIDs {
            if let peripheral = activeLEPeripherals.removeValue(forKey: peripheralID),
               peripheral.state == .connecting || peripheral.state == .connected {
                manager.cancelPeripheralConnection(peripheral)
            }
        }
    }

    /// Re-arm all persisted LE devices and self-heal any paired HID peripherals still tagged DoNotAutoConnect
    func rearmAllPendingLEDevicesOnWake() {
        let manager = ensureCentralManager()
        guard manager.state == .poweredOn else {
            Log.bluetooth.info("Deferring LE wake re-arm until CoreBluetooth reaches poweredOn")
            return
        }
        refreshKnownLEHIDPeripherals(recoverDoNotAutoConnect: true)
    }

    func refreshKnownLEHIDPeripherals(recoverDoNotAutoConnect: Bool) {
        let manager = ensureCentralManager()
        guard manager.state == .poweredOn else { return }

        let retrieveTagsSel = NSSelectorFromString("retrievePeripheralsWithTags:completion:")
        guard manager.responds(to: retrieveTagsSel) else {
            if recoverDoNotAutoConnect {
                rearmPersistedLEAddresses()
            }
            return
        }

        let imp = manager.method(for: retrieveTagsSel)
        typealias RetrieveTagsFn = @convention(c) (
            AnyObject,
            Selector,
            NSArray,
            @escaping @convention(block) (NSArray) -> Void
        ) -> Void
        let fn = unsafeBitCast(imp, to: RetrieveTagsFn.self)
        let tags: NSArray = ["_HID_DEVICE_", "HasBuiltinServices", "DoNotAutoConnect"]
        fn(manager, retrieveTagsSel, tags) { [weak self] rawList in
            let discoveredIDs = Array(Set(((rawList as? [CBPeripheral]) ?? []).map(\.identifier)))
            Task { @MainActor [weak self] in
                self?.processDiscoveredLEHIDPeripheralIDs(
                    discoveredIDs,
                    recoverDoNotAutoConnect: recoverDoNotAutoConnect
                )
            }
        }
    }

    private func processDiscoveredLEHIDPeripheralIDs(
        _ peripheralIDs: [UUID],
        recoverDoNotAutoConnect: Bool
    ) {
        guard let manager = centralManager, manager.state == .poweredOn else { return }
        let peripherals = manager.retrievePeripherals(withIdentifiers: peripheralIDs)
        let paired = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []

        for peripheral in peripherals {
            knownLEPeripheralsByID[peripheral.identifier] = peripheral
            let matchedAddress = matchPairedAddress(for: peripheral, in: paired)
            if let matchedAddress {
                recordLEMapping(address: matchedAddress, peripheralID: peripheral.identifier)
            }

            if recoverDoNotAutoConnect,
               sleepGuardHandler == nil,
               peripheralHasTag(peripheral, tag: "DoNotAutoConnect") {
                let name = peripheral.name ?? matchedAddress ?? peripheral.identifier.uuidString
                let uid = peripheral.identifier.uuidString
                Log.bluetooth.notice(
                    "Self-healing BLE HID peripheral stuck with DoNotAutoConnect: \(name, privacy: .public) [\(uid, privacy: .public)]"
                )
                _ = rearmLEPeripheralOnWake(peripheral, address: matchedAddress)
            }
        }

        if sleepGuardHandler != nil {
            registerLEConnectionEventsForSleepTargets()
        } else if recoverDoNotAutoConnect {
            rearmPersistedLEAddresses()
        }
    }

    private func matchPairedAddress(for peripheral: CBPeripheral, in paired: [IOBluetoothDevice]) -> String? {
        if let mapped = leAddressByPeripheralID[peripheral.identifier],
           paired.contains(where: {
               guard let addr = $0.addressString else { return false }
               return Preferences.normalizedBluetoothAddress(addr) == Preferences.normalizedBluetoothAddress(mapped)
           }) {
            return mapped
        }
        guard let peripheralName = peripheral.name?.trimmingCharacters(in: .whitespacesAndNewlines),
              !peripheralName.isEmpty else {
            return nil
        }
        for device in paired {
            guard let addr = device.addressString, !addr.isEmpty,
                  let devName = (device.name ?? device.nameOrAddress)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  devName.caseInsensitiveCompare(peripheralName) == .orderedSame else {
                continue
            }
            return addr
        }
        return nil
    }

    func rearmPersistedLEAddresses() {
        guard sleepGuardHandler == nil, !leWakeRearmAddresses.isEmpty else { return }
        for address in Array(leWakeRearmAddresses) {
            _ = rearmLEDeviceOnWake(address: address)
        }
    }

    @discardableResult
    func rearmLEDeviceOnWake(address: String) -> Bool {
        let key = Preferences.normalizedBluetoothAddress(address)
        guard leWakeRearmAddresses.contains(key) else { return false }

        if let device = findDevice(address: address), device.isConnected() {
            clearLEWakeRearmNeeded(address: address)
            return true
        }

        let manager = ensureCentralManager()
        guard manager.state == .poweredOn else {
            Log.bluetooth.info("Deferring LE wake re-arm until Bluetooth poweredOn: \(address, privacy: .public)")
            return false
        }

        guard let peripheral = resolveValidatedLEPeripheral(forAddress: address, using: manager) else {
            return false
        }
        return rearmLEPeripheralOnWake(peripheral, address: address)
    }

    @discardableResult
    func rearmLEPeripheralOnWake(_ peripheral: CBPeripheral, address: String?) -> Bool {
        let manager = ensureCentralManager()
        guard manager.state == .poweredOn, sleepGuardHandler == nil else { return false }

        let peripheralID = peripheral.identifier
        let tracked = activeLEPeripherals[peripheralID] ?? peripheral

        if retrieveAllConnectedPeripherals(using: manager).contains(where: { $0.identifier == peripheralID }) {
            if let address {
                clearLEWakeRearmNeeded(address: address)
                triggerSystemHIDHandoff(address: address)
            }
            return true
        }

        if pendingLEReconnectIDs.contains(peripheralID), tracked.state == .connecting {
            return true
        }

        let label = address ?? tracked.name ?? peripheralID.uuidString
        let uid = peripheralID.uuidString
        Log.bluetooth.info("Re-arming LE connect: \(label, privacy: .public) [\(uid, privacy: .public)]")

        leWakeRearmReleaseTasks.removeValue(forKey: peripheralID)?.cancel()
        pendingLEDisconnectIDs.remove(peripheralID)
        pendingLEDisconnectSuppressAutoConnect.removeValue(forKey: peripheralID)
        retriedLEDisconnectIDs.remove(peripheralID)
        pendingLEReconnectIDs.insert(peripheralID)
        activeLEPeripherals[peripheralID] = tracked
        knownLEPeripheralsByID[peripheralID] = tracked
        manager.connect(tracked, options: nil)
        return true
    }

    func handleLEWakeReconnectCompleted(peripheral: CBPeripheral, name: String) {
        let identifier = peripheral.identifier
        let uid = identifier.uuidString
        Log.bluetooth.info("LE peripheral reconnected on wake: \(name, privacy: .public) [\(uid, privacy: .public)]")

        let address = resolveAddress(forPeripheralID: identifier, name: name)
        if let address {
            clearLEWakeRearmNeeded(address: address)
            triggerSystemHIDHandoff(address: address)
        }
        scheduleWakeRearmRelease(for: peripheral, address: address)
    }

    private func resolveValidatedLEPeripheral(forAddress address: String, using manager: CBCentralManager) -> CBPeripheral? {
        let key = Preferences.normalizedBluetoothAddress(address)
        let connected = retrieveAllConnectedPeripherals(using: manager)
        let connectedIDs = Set(connected.map(\.identifier))

        if let cachedID = cachedLEPeripheralIDs[key],
           let cached = retrieveLEPeripheral(by: cachedID, using: manager),
           isValidatedLEPeripheral(cached, connectedIDs: connectedIDs) {
            return cached
        }

        guard let device = findDevice(address: address),
              let deviceName = (device.name ?? device.nameOrAddress)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !deviceName.isEmpty else {
            return nil
        }

        if let matched = connected.first(where: {
            $0.name?.trimmingCharacters(in: .whitespacesAndNewlines)
                .caseInsensitiveCompare(deviceName) == .orderedSame
        }) ?? knownLEPeripheralsByID.values.first(where: {
            $0.name?.trimmingCharacters(in: .whitespacesAndNewlines)
                .caseInsensitiveCompare(deviceName) == .orderedSame
        }) {
            recordLEMapping(address: address, peripheralID: matched.identifier)
            return matched
        }
        return nil
    }

    private func triggerSystemHIDHandoff(address: String) {
        let resolvedAddress = findDevice(address: address)?.addressString ?? address
        Task.detached(priority: .utility) {
            guard let device = IOBluetoothDevice(addressString: resolvedAddress), !device.isConnected() else {
                return
            }
            let status = device.openConnection()
            Log.bluetooth.info(
                "System HID handoff openConnection for \(resolvedAddress, privacy: .public) returned: \(status)"
            )
        }
    }

    private func scheduleWakeRearmRelease(for peripheral: CBPeripheral, address: String?) {
        let identifier = peripheral.identifier
        leWakeRearmReleaseTasks.removeValue(forKey: identifier)?.cancel()
        leWakeRearmReleaseTasks[identifier] = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.wakeRearmMinHoldDuration)
            guard let self, !Task.isCancelled, sleepGuardHandler == nil else { return }

            if let address {
                for _ in 0 ..< Self.wakeRearmMaxPollAttempts {
                    if findDevice(address: address)?.isConnected() == true {
                        break
                    }
                    try? await Task.sleep(nanoseconds: Self.wakeRearmPollInterval)
                    guard !Task.isCancelled, sleepGuardHandler == nil else { return }
                }
            }

            leWakeRearmReleaseTasks.removeValue(forKey: identifier)
            if let manager = centralManager,
               manager.state == .poweredOn,
               let active = activeLEPeripherals.removeValue(forKey: identifier) {
                manager.cancelPeripheralConnection(active)
            }
        }
    }
}
