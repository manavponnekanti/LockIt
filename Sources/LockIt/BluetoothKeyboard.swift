import AppKit
import Observation
@preconcurrency import CoreBluetooth

/// Presents this Mac as a Bluetooth Low Energy keyboard (HID over GATT) to one paired iPhone or iPad.
/// Text is sent as standard U.S. keyboard reports. Nothing typed is logged or stored.
@MainActor
@Observable
final class BluetoothKeyboard: NSObject, @preconcurrency CBPeripheralManagerDelegate {
    nonisolated static let advertisedName = "LockIt Keyboard"

    enum State: Equatable {
        case idle, starting, off, unauthorized, unsupported, failed, waiting, connected, multiple
    }

    enum Issue: LocalizedError {
        case notConnected, multiple, disconnected, unsupportedText

        var errorDescription: String? {
            switch self {
            case .notConnected: "Connect your device to \(BluetoothKeyboard.advertisedName) in Settings › Bluetooth first."
            case .multiple: "More than one device is connected. Disconnect the other one in its Settings › Bluetooth."
            case .disconnected: "The keyboard disconnected before typing finished. Clear any partial entry and try again."
            case .unsupportedText: "LockIt can type text made of printable ASCII characters only. You can finish without recovery and get the PIN from your partner."
            }
        }
    }

    struct Key {
        let usage: UInt8
        var modifiers: UInt8 = 0
        static let shift: UInt8 = 0x02
        static let command: UInt8 = 0x08
        static let backspace = Key(usage: 0x2a)
        static let selectAll = Key(usage: 0x04, modifiers: command)
    }

    private(set) var state = State.idle
    private(set) var sending = false
    private(set) var authorization = CBManager.authorization
    var hasAccess: Bool { authorization == .allowedAlways }
    /// The name iOS lists after pairing, which is usually this Mac's name.
    static let macName = Host.current().localizedName ?? "this Mac"
    var isConnected: Bool { state == .connected }

    @ObservationIgnored private var manager: CBPeripheralManager?
    @ObservationIgnored private var pendingServices: [CBMutableService] = []
    @ObservationIgnored private var readValues: [CBUUID: Data] = [:]
    @ObservationIgnored private var input: CBMutableCharacteristic?
    @ObservationIgnored private var bootInput: CBMutableCharacteristic?
    @ObservationIgnored private var subscribers: [UUID: CBCentral] = [:]
    @ObservationIgnored private var protocols: [UUID: UInt8] = [:]
    @ObservationIgnored private var advertisingRequested = false
    @ObservationIgnored private var active = false

    // USB keyboard application collection, report ID 1. Eight-byte input and one-byte LED output.
    private static let reportMap = Data([
        0x05, 0x01, 0x09, 0x06, 0xa1, 0x01, 0x85, 0x01,
        0x05, 0x07, 0x19, 0xe0, 0x29, 0xe7, 0x15, 0x00, 0x25, 0x01,
        0x75, 0x01, 0x95, 0x08, 0x81, 0x02,
        0x75, 0x08, 0x95, 0x01, 0x81, 0x01,
        0x05, 0x07, 0x19, 0x00, 0x29, 0x65, 0x15, 0x00, 0x25, 0x65,
        0x75, 0x08, 0x95, 0x06, 0x81, 0x00,
        0x05, 0x08, 0x19, 0x01, 0x29, 0x05, 0x15, 0x00, 0x25, 0x01,
        0x75, 0x01, 0x95, 0x05, 0x91, 0x02,
        0x75, 0x03, 0x95, 0x01, 0x91, 0x01, 0xc0,
    ])

    // MARK: Lifecycle

    /// Asks macOS for Bluetooth permission without advertising, or opens Privacy settings
    /// if access was already denied, since macOS shows its prompt only once.
    func requestAccess() {
        refreshAuthorization()
        switch authorization {
        case .notDetermined:
            if manager == nil { manager = CBPeripheralManager(delegate: self, queue: .main) }
        case .denied, .restricted:
            openPrivacySettings()
        default:
            break
        }
    }

    func refreshAuthorization() {
        authorization = CBManager.authorization
        if hasAccess, state == .unauthorized { state = .starting }
    }

    func openPrivacySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth") else { return }
        NSWorkspace.shared.open(url)
    }

    /// Starts advertising. The first call asks macOS for Bluetooth permission if needed.
    func start() {
        guard !active else { return }
        active = true
        state = .starting
        if let manager {
            if manager.state == .poweredOn { publish(on: manager) } else { peripheralManagerDidUpdateState(manager) }
        } else {
            manager = CBPeripheralManager(delegate: self, queue: .main)
        }
    }

    /// Stops advertising and disconnects any connected device.
    func stop() {
        if let manager, manager.state == .poweredOn {
            manager.stopAdvertising()
            manager.removeAllServices()
        }
        manager?.delegate = nil
        manager = nil
        active = false
        reset()
        state = .idle
    }

    private func reset() {
        subscribers.removeAll()
        protocols.removeAll()
        pendingServices.removeAll()
        advertisingRequested = false
    }

    func peripheralManagerDidUpdateState(_ manager: CBPeripheralManager) {
        guard manager === self.manager else { return }
        authorization = CBManager.authorization
        // A manager created only to request access does not advertise.
        guard active else { return }
        switch manager.state {
        case .poweredOn: publish(on: manager)
        case .unauthorized: state = .unauthorized
        case .poweredOff: state = .off
        case .unsupported: state = .unsupported
        case .resetting, .unknown: state = .starting
        @unknown default: state = .unsupported
        }
        if manager.state != .poweredOn { reset() }
    }

    private func publish(on manager: CBPeripheralManager) {
        manager.stopAdvertising()
        manager.removeAllServices()
        reset()
        readValues.removeAll()

        let input = characteristic("2A4D", [.read, .notify, .notifyEncryptionRequired], .readEncryptionRequired, value: Data(count: 8))
        input.descriptors = [CBMutableDescriptor(type: CBUUID(string: "2908"), value: Data([1, 1]))]
        let led = characteristic("2A4D", [.write, .writeWithoutResponse], .writeEncryptionRequired)
        led.descriptors = [CBMutableDescriptor(type: CBUUID(string: "2908"), value: Data([1, 2]))]
        let bootInput = characteristic("2A22", [.read, .notify, .notifyEncryptionRequired], .readEncryptionRequired, value: Data(count: 8))
        self.input = input
        self.bootInput = bootInput

        let keyboard = CBMutableService(type: serviceUUID("1812"), primary: true)
        keyboard.characteristics = [
            characteristic("2A4A", .read, .readEncryptionRequired, value: Data([0x11, 0x01, 0, 2])),
            characteristic("2A4B", .read, .readEncryptionRequired, value: Self.reportMap),
            characteristic("2A4C", .writeWithoutResponse, .writeEncryptionRequired),
            characteristic("2A4E", [.read, .writeWithoutResponse], [.readEncryptionRequired, .writeEncryptionRequired]),
            input, led, bootInput,
            characteristic("2A32", [.write, .writeWithoutResponse], .writeEncryptionRequired),
        ]
        let information = CBMutableService(type: serviceUUID("180A"), primary: true)
        information.characteristics = [
            characteristic("2A50", .read, .readable, value: Data([1, 0xff, 0xff, 1, 0, 1, 0])),
        ]
        let battery = CBMutableService(type: serviceUUID("180F"), primary: true)
        battery.characteristics = [characteristic("2A19", [.read, .notify], .readable, value: Data([100]))]
        pendingServices = [keyboard, information, battery]
        state = .starting
        addNextService(using: manager)
    }

    private func serviceUUID(_ value: String) -> CBUUID {
        CBUUID(string: "0000\(value)-0000-1000-8000-00805F9B34FB")
    }

    private func characteristic(_ value: String, _ properties: CBCharacteristicProperties,
                                _ permissions: CBAttributePermissions, value data: Data? = nil) -> CBMutableCharacteristic {
        let uuid = CBUUID(string: value)
        if let data { readValues[uuid] = data }
        return CBMutableCharacteristic(type: uuid, properties: properties, value: nil, permissions: permissions)
    }

    private func addNextService(using manager: CBPeripheralManager) {
        if pendingServices.isEmpty {
            startAdvertising(using: manager)
        } else {
            manager.add(pendingServices.removeFirst())
        }
    }

    private func startAdvertising(using manager: CBPeripheralManager) {
        guard manager.state == .poweredOn, subscribers.isEmpty else { return }
        state = .waiting
        // CoreBluetooth reports an error if advertising is requested again before it has started.
        guard !manager.isAdvertising, !advertisingRequested else { return }
        advertisingRequested = true
        manager.startAdvertising([
            CBAdvertisementDataLocalNameKey: Self.advertisedName,
            CBAdvertisementDataServiceUUIDsKey: [CBUUID(string: "1812")],
        ])
    }

    private func stopAdvertising(using manager: CBPeripheralManager) {
        manager.stopAdvertising()
        advertisingRequested = false
    }

    func peripheralManager(_ manager: CBPeripheralManager, didAdd service: CBService, error: (any Error)?) {
        guard manager === self.manager else { return }
        if error != nil {
            state = .failed
            return
        }
        addNextService(using: manager)
    }

    func peripheralManagerDidStartAdvertising(_ manager: CBPeripheralManager, error: (any Error)?) {
        guard manager === self.manager else { return }
        if error != nil, !manager.isAdvertising {
            advertisingRequested = false
            if subscribers.isEmpty { state = .failed }
        }
    }

    // MARK: GATT requests

    func peripheralManager(_ manager: CBPeripheralManager, didReceiveRead request: CBATTRequest) {
        let uuid = request.characteristic.uuid
        let value = uuid == CBUUID(string: "2A4E")
            ? Data([protocols[request.central.identifier, default: 1]])
            : readValues[uuid]
        guard let value else { manager.respond(to: request, withResult: .readNotPermitted); return }
        guard request.offset <= value.count else { manager.respond(to: request, withResult: .invalidOffset); return }
        request.value = Data(value.dropFirst(request.offset))
        manager.respond(to: request, withResult: .success)
    }

    func peripheralManager(_ manager: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        guard let first = requests.first else { return }
        guard requests.allSatisfy({ $0.offset == 0 && $0.value?.count == 1 }) else {
            manager.respond(to: first, withResult: .invalidAttributeValueLength)
            return
        }
        for request in requests where request.characteristic.uuid == CBUUID(string: "2A4E") {
            if let mode = request.value?.first, mode <= 1 { protocols[request.central.identifier] = mode }
        }
        manager.respond(to: first, withResult: .success)
    }

    func peripheralManager(_ manager: CBPeripheralManager, central: CBCentral, didSubscribeTo characteristic: CBCharacteristic) {
        guard manager === self.manager,
              let report = characteristic as? CBMutableCharacteristic,
              report === input || report === bootInput else { return }
        subscribers[central.identifier] = central
        _ = manager.updateValue(Data(count: 8), for: report, onSubscribedCentrals: [central])
        stopAdvertising(using: manager)
        state = subscribers.count == 1 ? .connected : .multiple
    }

    func peripheralManager(_ manager: CBPeripheralManager, central: CBCentral, didUnsubscribeFrom characteristic: CBCharacteristic) {
        guard manager === self.manager else { return }
        let subscribed = [input, bootInput].compactMap { $0 }.contains { report in
            report.subscribedCentrals?.contains { $0.identifier == central.identifier } == true
        }
        if !subscribed {
            subscribers[central.identifier] = nil
            protocols[central.identifier] = nil
        }
        switch subscribers.count {
        case 0: startAdvertising(using: manager)
        case 1: state = .connected
        default: state = .multiple
        }
    }

    // MARK: Typing

    static func accepts(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.count <= 1024 && keys(for: text) != nil
    }

    /// Throws unless exactly one device is connected.
    func requireConnection() throws {
        switch state {
        case .connected: return
        case .multiple: throw Issue.multiple
        default: throw Issue.notConnected
        }
    }

    func type(_ text: String) async throws {
        guard let keys = Self.keys(for: text), !keys.isEmpty else { throw Issue.unsupportedText }
        try await press(keys)
    }

    /// Selects all text in the focused field, then deletes it.
    func clearField(maximumLength: Int) async throws {
        try await press([Key.selectAll] + Array(repeating: Key.backspace, count: maximumLength))
    }

    func press(_ keys: [Key]) async throws {
        try requireConnection()
        guard !sending, let central = subscribers.values.first else { throw Issue.notConnected }
        let report = protocols[central.identifier, default: 1] == 0 ? bootInput : input
        guard let report else { throw Issue.notConnected }
        sending = true
        defer { sending = false }
        for key in keys {
            guard await send(Data([key.modifiers, 0, key.usage, 0, 0, 0, 0, 0]), to: central, using: report),
                  await send(Data(count: 8), to: central, using: report) else {
                throw Issue.disconnected
            }
        }
    }

    private func send(_ bytes: Data, to central: CBCentral, using report: CBMutableCharacteristic) async -> Bool {
        for _ in 0..<40 {
            // Stop if the bound device disconnected or another one joined.
            guard let manager, subscribers.count == 1, subscribers[central.identifier] != nil,
                  report.subscribedCentrals?.contains(where: { $0.identifier == central.identifier }) == true else { return false }
            if manager.updateValue(bytes, for: report, onSubscribedCentrals: [central]) {
                try? await Task.sleep(for: .milliseconds(45))
                return true
            }
            // The send queue is full; wait for it to drain.
            try? await Task.sleep(for: .milliseconds(40))
        }
        return false
    }

    /// USB HID usages for a U.S. keyboard layout. Returns nil for characters outside printable ASCII.
    static func keys(for text: String) -> [Key]? {
        var keys: [Key] = []
        for byte in text.utf8 {
            guard let key = key(for: byte) else { return nil }
            keys.append(key)
        }
        return keys
    }

    private static let symbols: [UInt8: (UInt8, Bool)] = {
        var table: [UInt8: (UInt8, Bool)] = [:]
        let rows: [(Character, Character, UInt8)] = [
            ("1", "!", 0x1e), ("2", "@", 0x1f), ("3", "#", 0x20), ("4", "$", 0x21), ("5", "%", 0x22),
            ("6", "^", 0x23), ("7", "&", 0x24), ("8", "*", 0x25), ("9", "(", 0x26), ("0", ")", 0x27),
            ("-", "_", 0x2d), ("=", "+", 0x2e), ("[", "{", 0x2f), ("]", "}", 0x30), ("\\", "|", 0x31),
            (";", ":", 0x33), ("'", "\"", 0x34), ("`", "~", 0x35), (",", "<", 0x36), (".", ">", 0x37),
            ("/", "?", 0x38),
        ]
        for (plain, shifted, usage) in rows {
            table[plain.asciiValue!] = (usage, false)
            table[shifted.asciiValue!] = (usage, true)
        }
        table[0x20] = (0x2c, false)
        return table
    }()

    private static func key(for byte: UInt8) -> Key? {
        switch byte {
        case 0x61...0x7a: return Key(usage: 0x04 + byte - 0x61)
        case 0x41...0x5a: return Key(usage: 0x04 + byte - 0x41, modifiers: Key.shift)
        default:
            guard let (usage, shift) = symbols[byte] else { return nil }
            return Key(usage: usage, modifiers: shift ? Key.shift : 0)
        }
    }
}
