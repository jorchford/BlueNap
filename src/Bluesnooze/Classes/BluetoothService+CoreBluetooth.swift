//
//  BluetoothService+CoreBluetooth.swift
//  Bluesnooze
//
//  Created on 2026-12-06.
//

import CoreBluetooth
import Foundation
import IOBluetooth
import os

// MARK: - CoreBluetooth LE HID Disconnect & Connection Event Interception

extension BluetoothService: CBCentralManagerDelegate {
    private static let recentLEEventTTL: TimeInterval = 2.0

    @discardableResult
    func ensureCentralManager() -> CBCentralManager {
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

    func recordLEMapping(address: String, peripheralID: UUID) {
        let key = Preferences.normalizedBluetoothAddress(address)
        let changed = cachedLEPeripheralIDs[key] != peripheralID
        cachedLEPeripheralIDs[key] = peripheralID
        leAddressByPeripheralID[peripheralID] = address
        if changed {
            persistLEMappings()
            if sleepGuardHandler != nil {
                let uuids = sleepTargetAddresses.compactMap {
                    cachedLEPeripheralIDs[Preferences.normalizedBluetoothAddress($0)]
                }
                setLEConnectionEventOptions(for: Array(Set(uuids)))
            }
        }
    }

    func peripheralTags(for peripheral: CBPeripheral) -> [String] {
        let getTagsSelector = NSSelectorFromString("getTags")
        guard peripheral.responds(to: getTagsSelector),
              let raw = peripheral.perform(getTagsSelector)?.takeUnretainedValue() as? [String] else {
            return []
        }
        return raw
    }

    func peripheralHasTag(_ peripheral: CBPeripheral, tag: String) -> Bool {
        let hasTagSelector = NSSelectorFromString("hasTag:")
        if peripheral.responds(to: hasTagSelector) {
            let imp = peripheral.method(for: hasTagSelector)
            typealias HasTagFn = @convention(c) (AnyObject, Selector, NSString) -> Bool
            let fn = unsafeBitCast(imp, to: HasTagFn.self)
            return fn(peripheral, hasTagSelector, tag as NSString)
        }
        return peripheralTags(for: peripheral).contains(tag)
    }

    func isValidatedLEPeripheral(_ peripheral: CBPeripheral, connectedIDs: Set<UUID> = []) -> Bool {
        if connectedIDs.contains(peripheral.identifier) || knownLEPeripheralsByID[peripheral.identifier] != nil {
            return true
        }
        if let name = peripheral.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return true
        }
        return !peripheralTags(for: peripheral).isEmpty
    }

    func cacheLEIdentifierIfAvailable(for device: IOBluetoothDevice, address: String) {
        let key = Preferences.normalizedBluetoothAddress(address)
        guard let manager = centralManager, manager.state == .poweredOn else { return }

        // Never overwrite an already-validated CoreBluetooth BLE UUID with IOBluetoothDevice.peer,
        // because IOBluetoothDevice.peer.identifier can be a synthetic Classic/shim UUID that does
        // not match the real BLE HID CBPeripheral UUID in bluetoothd.
        if let existingID = cachedLEPeripheralIDs[key],
           let existing = retrieveLEPeripheral(by: existingID, using: manager),
           isValidatedLEPeripheral(existing) {
            return
        }

        let peerSelector = NSSelectorFromString("peer")
        guard device.responds(to: peerSelector),
              let peer = device.perform(peerSelector)?.takeUnretainedValue() as? CBPeer,
              let candidate = retrieveLEPeripheral(by: peer.identifier, using: manager),
              isValidatedLEPeripheral(candidate) else {
            return
        }
        recordLEMapping(address: address, peripheralID: candidate.identifier)
    }

    func retrieveLEPeripheral(by identifier: UUID, using manager: CBCentralManager) -> CBPeripheral? {
        if let active = activeLEPeripherals[identifier] {
            return active
        }
        if let known = knownLEPeripheralsByID[identifier] {
            return known
        }
        return manager.retrievePeripherals(withIdentifiers: [identifier]).first
    }

    func hasConnectedLEPeripheral(forAddress address: String) -> Bool {
        guard let device = findDevice(address: address) else { return false }
        return findConnectedOrRecentLEPeripheral(for: device, address: address) != nil
    }

    func findConnectedOrRecentLEPeripheral(for device: IOBluetoothDevice, address: String) -> CBPeripheral? {
        let manager = ensureCentralManager()
        guard manager.state == .poweredOn else { return nil }

        let key = Preferences.normalizedBluetoothAddress(address)
        cacheLEIdentifierIfAvailable(for: device, address: address)
        let knownID = cachedLEPeripheralIDs[key]
        let candidates = retrieveAllConnectedPeripherals(using: manager)

        if let knownID {
            if let connected = candidates.first(where: { $0.identifier == knownID }) {
                return connected
            }
            if let eventTime = recentLEConnectionEvents[knownID],
               Date().timeIntervalSince(eventTime) < Self.recentLEEventTTL,
               let recent = retrieveLEPeripheral(by: knownID, using: manager) {
                return recent
            }
        }

        let deviceName = (device.name ?? device.nameOrAddress ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !deviceName.isEmpty else { return nil }

        if let matched = candidates.first(where: { peripheral in
            guard let peripheralName = peripheral.name?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !peripheralName.isEmpty else {
                return false
            }
            return peripheralName.caseInsensitiveCompare(deviceName) == .orderedSame
        }) {
            knownLEPeripheralsByID[matched.identifier] = matched
            recordLEMapping(address: address, peripheralID: matched.identifier)
            return matched
        }
        return nil
    }

    func retrieveAllConnectedPeripherals(using manager: CBCentralManager) -> [CBPeripheral] {
        let allowAllSelector = NSSelectorFromString("retrieveConnectedPeripheralsWithServices:allowAll:")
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

    func registerLEConnectionEventsForSleepTargets() {
        let manager = ensureCentralManager()
        guard manager.state == .poweredOn, !sleepTargetAddresses.isEmpty else { return }

        var targetUUIDs: [UUID] = []
        let connectedPeripherals = retrieveAllConnectedPeripherals(using: manager)
        let connectedIDs = Set(connectedPeripherals.map(\.identifier))
        for address in sleepTargetAddresses {
            let key = Preferences.normalizedBluetoothAddress(address)
            if let device = findDevice(address: address) {
                let deviceName = (device.name ?? device.nameOrAddress)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !deviceName.isEmpty,
                   let matched = connectedPeripherals.first(where: {
                       $0.name?.trimmingCharacters(in: .whitespacesAndNewlines)
                           .caseInsensitiveCompare(deviceName) == .orderedSame
                   }) ?? knownLEPeripheralsByID.values.first(where: {
                       $0.name?.trimmingCharacters(in: .whitespacesAndNewlines)
                           .caseInsensitiveCompare(deviceName) == .orderedSame
                   }) {
                    knownLEPeripheralsByID[matched.identifier] = matched
                    recordLEMapping(address: address, peripheralID: matched.identifier)
                } else {
                    cacheLEIdentifierIfAvailable(for: device, address: address)
                }
            }
            if let uuid = cachedLEPeripheralIDs[key],
               let candidate = retrieveLEPeripheral(by: uuid, using: manager),
               isValidatedLEPeripheral(candidate, connectedIDs: connectedIDs),
               !targetUUIDs.contains(uuid) {
                targetUUIDs.append(uuid)
            }
        }
        setLEConnectionEventOptions(for: targetUUIDs)
    }

    func setLEConnectionEventOptions(for identifiers: [UUID]) {
        guard let manager = centralManager, manager.state == .poweredOn else { return }
        let selector = NSSelectorFromString("registerForConnectionEventsWithOptions:")
        guard manager.responds(to: selector) else { return }
        let imp = manager.method(for: selector)
        typealias RegisterEventsFn = @convention(c) (AnyObject, Selector, NSDictionary?) -> Void
        let fn = unsafeBitCast(imp, to: RegisterEventsFn.self)
        if identifiers.isEmpty {
            fn(manager, selector, nil)
        } else {
            let options: NSDictionary = [
                "kCBConnectionEventMatchingOptionPeripheralUUIDs": identifiers.map { $0 as NSUUID }
            ]
            fn(manager, selector, options)
            Log.bluetooth.debug("Registered LE sleep connection events for \(identifiers.count) target(s)")
        }
    }

    func requestLEDisconnect(_ peripheral: CBPeripheral, suppressBuiltInAutoConnect: Bool) -> Bool {
        let manager = ensureCentralManager()
        guard manager.state == .poweredOn else { return false }

        let peripheralID = peripheral.identifier
        let tracked = activeLEPeripherals[peripheralID] ?? peripheral
        activeLEPeripherals[peripheralID] = tracked
        knownLEPeripheralsByID[peripheralID] = tracked
        leWakeRearmReleaseTasks.removeValue(forKey: peripheralID)?.cancel()
        pendingLEReconnectIDs.remove(peripheralID)
        pendingLEDisconnectSuppressAutoConnect[peripheralID] = suppressBuiltInAutoConnect

        if tracked.state == .connected {
            pendingLEDisconnectIDs.remove(peripheralID)
            retriedLEDisconnectIDs.remove(peripheralID)
            return cancelLEPeripheralConnection(tracked, suppressBuiltInAutoConnect: suppressBuiltInAutoConnect)
        }

        if pendingLEDisconnectIDs.contains(peripheralID), tracked.state == .connecting {
            return true
        }

        // Attach to the system-connected peripheral first so bluetoothd registers it in this
        // client session's connected map, then issue Force disconnect inside didConnect (~5ms).
        pendingLEDisconnectIDs.insert(peripheralID)
        let uid = peripheralID.uuidString
        Log.bluetooth.info(
            "Attaching LE session before disconnect [uuid: \(uid, privacy: .public) suppressAuto:\(suppressBuiltInAutoConnect)]"
        )
        manager.connect(tracked, options: nil)
        return true
    }

    private func cancelLEPeripheralConnection(
        _ peripheral: CBPeripheral,
        suppressBuiltInAutoConnect: Bool
    ) -> Bool {
        let manager = ensureCentralManager()
        guard manager.state == .poweredOn else { return false }

        let cancelWithOptions = NSSelectorFromString("cancelPeripheralConnection:options:")
        if manager.responds(to: cancelWithOptions) {
            let imp = manager.method(for: cancelWithOptions)
            typealias CancelFn = @convention(c) (AnyObject, Selector, CBPeripheral, NSDictionary) -> Void
            let fn = unsafeBitCast(imp, to: CancelFn.self)
            var rawOptions: [String: Any] = ["kCBCancelConnectOptionForce": true]
            if suppressBuiltInAutoConnect {
                rawOptions["kCBCancelConnectOptionDoNotAutoConnectBuiltInServices"] = true
            }
            fn(manager, cancelWithOptions, peripheral, rawOptions as NSDictionary)
            let uid = peripheral.identifier.uuidString
            Log.bluetooth.info(
                "Requested CoreBluetooth force disconnect [uuid: \(uid, privacy: .public) suppressAuto:\(suppressBuiltInAutoConnect)]"
            )
            return true
        }

        manager.cancelPeripheralConnection(peripheral)
        return true
    }

    func resolveAddress(forPeripheralID identifier: UUID, name: String) -> String? {
        if let mapped = leAddressByPeripheralID[identifier] {
            return mapped
        }
        guard let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] else { return nil }
        let peerSelector = NSSelectorFromString("peer")
        for device in paired {
            guard let addr = device.addressString, !addr.isEmpty else { continue }
            if device.responds(to: peerSelector),
               let peer = device.perform(peerSelector)?.takeUnretainedValue() as? CBPeer,
               peer.identifier == identifier {
                recordLEMapping(address: addr, peripheralID: identifier)
                return addr
            }
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        for device in paired {
            guard let addr = device.addressString, !addr.isEmpty,
                  let devName = (device.name ?? device.nameOrAddress)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  devName.caseInsensitiveCompare(trimmed) == .orderedSame else {
                continue
            }
            recordLEMapping(address: addr, peripheralID: identifier)
            return addr
        }
        return nil
    }

    private func handleLEPeripheralDidConnect(identifier: UUID, name: String) {
        guard let peripheral = activeLEPeripherals[identifier] else { return }
        if pendingLEDisconnectIDs.remove(identifier) != nil {
            retriedLEDisconnectIDs.remove(identifier)
            let suppress = pendingLEDisconnectSuppressAutoConnect.removeValue(forKey: identifier) ?? false
            Log.bluetooth.info(
                "LE session attached for \(name, privacy: .public) [\(identifier.uuidString, privacy: .public)]; firing force disconnect"
            )
            _ = cancelLEPeripheralConnection(peripheral, suppressBuiltInAutoConnect: suppress)
        } else if pendingLEReconnectIDs.remove(identifier) != nil {
            handleLEWakeReconnectCompleted(peripheral: peripheral, name: name)
        }
    }

    private func clearLEPeripheralState(identifier: UUID, name: String, event: String, errorDescription: String?) {
        let wasPendingDisconnect = pendingLEDisconnectIDs.remove(identifier) != nil
        let suppress = pendingLEDisconnectSuppressAutoConnect.removeValue(forKey: identifier) ?? false
        pendingLEReconnectIDs.remove(identifier)
        leWakeRearmReleaseTasks.removeValue(forKey: identifier)?.cancel()
        recentLEConnectionEvents.removeValue(forKey: identifier)
        activeLEPeripherals.removeValue(forKey: identifier)
        let err = errorDescription ?? "none"
        let uid = identifier.uuidString
        Log.bluetooth.info(
            "LE \(event, privacy: .public): \(name, privacy: .public) [\(uid, privacy: .public)] err:\(err, privacy: .public)"
        )

        // If a stale disconnect callback arrived while attaching and bluetoothd still reports the LE link active, retry once
        if wasPendingDisconnect,
           sleepGuardHandler != nil,
           !retriedLEDisconnectIDs.contains(identifier),
           let manager = centralManager,
           manager.state == .poweredOn,
           let stillConnected = retrieveAllConnectedPeripherals(using: manager).first(where: { $0.identifier == identifier }) {
            retriedLEDisconnectIDs.insert(identifier)
            _ = requestLEDisconnect(stillConnected, suppressBuiltInAutoConnect: suppress)
        } else {
            retriedLEDisconnectIDs.remove(identifier)
        }
    }

    // MARK: - CBCentralManagerDelegate

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let rawState = central.state.rawValue
        MainActor.assumeIsolated {
            Log.bluetooth.debug("CoreBluetooth central state: \(rawState)")
            if rawState == CBManagerState.poweredOn.rawValue {
                refreshKnownLEHIDPeripherals(recoverDoNotAutoConnect: sleepGuardHandler == nil)
                if sleepGuardHandler != nil {
                    registerLEConnectionEventsForSleepTargets()
                }
                if SettingsWindowController.shared.isWindowVisible {
                    AppState.shared.refreshHardwareStates()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        if SettingsWindowController.shared.isWindowVisible {
                            AppState.shared.refreshHardwareStates()
                        }
                    }
                }
            } else {
                for task in leWakeRearmReleaseTasks.values {
                    task.cancel()
                }
                leWakeRearmReleaseTasks.removeAll()
                pendingLEDisconnectIDs.removeAll()
                pendingLEDisconnectSuppressAutoConnect.removeAll()
                retriedLEDisconnectIDs.removeAll()
                pendingLEReconnectIDs.removeAll()
                recentLEConnectionEvents.removeAll()
                activeLEPeripherals.removeAll()
                if SettingsWindowController.shared.isWindowVisible {
                    AppState.shared.refreshHardwareStates()
                }
            }
        }
    }

    @objc(centralManager:connectionEventDidOccur:forPeripheral:)
    nonisolated func handleLEConnectionEvent(
        _: CBCentralManager,
        connectionEventDidOccur event: Int,
        forPeripheral peripheral: CBPeripheral
    ) {
        let id = peripheral.identifier
        let name = peripheral.name ?? ""
        MainActor.assumeIsolated {
            if event == 1 {
                recentLEConnectionEvents[id] = Date()
                if let manager = centralManager,
                   manager.state == .poweredOn,
                   let resolved = manager.retrievePeripherals(withIdentifiers: [id]).first {
                    activeLEPeripherals[id] = resolved
                }
                guard sleepGuardHandler != nil,
                      let address = resolveAddress(forPeripheralID: id, name: name) else {
                    return
                }
                Log.bluetooth.info(
                    "LE connection event during sleep: \(name, privacy: .public) [\(id.uuidString, privacy: .public)]"
                )
                sleepGuardHandler?(address)
            } else {
                recentLEConnectionEvents.removeValue(forKey: id)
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
