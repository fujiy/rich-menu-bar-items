import AppKit
import AudioToolbox
import CoreBluetooth
import IOBluetooth
import Combine
import Darwin

private final class BluetoothPowerSwitch: NSButton {
    override var intrinsicContentSize: NSSize { NSSize(width: 36, height: 20) }

    override func draw(_ dirtyRect: NSRect) {
        // Menu windows draw native controls as inactive, even when the switch is usable.
        let on = state == .on
        let track = NSRect(x: bounds.midX - 18, y: bounds.midY - 10, width: 36, height: 20)
        let trackColor = on ? NSColor.controlAccentColor : NSColor.labelColor.withAlphaComponent(0.19)
        trackColor.withSystemEffect(isEnabled ? .none : .disabled).setFill()
        NSBezierPath(roundedRect: track, xRadius: 10, yRadius: 10).fill()

        let onRight = on != (userInterfaceLayoutDirection == .rightToLeft)
        let knob = NSRect(x: onRight ? track.maxX - 18 : track.minX + 2,
                          y: track.minY + 2, width: 16, height: 16)
        NSColor.white.withAlphaComponent(isEnabled ? 1 : 0.65).setFill()
        NSBezierPath(ovalIn: knob).fill()
    }
}

final class BluetoothControls: NSObject, ObservableObject, CBCentralManagerDelegate {
    // IOBluetooth links these functions, but they are absent from its public headers.
    private typealias ReadPower = @convention(c) () -> Int32
    private typealias WritePower = @convention(c) (Int32) -> Void
    private static let powerAPI: (read: ReadPower, write: WritePower)? = {
        guard let handle = dlopen(nil, RTLD_LAZY) else { return nil }
        defer { dlclose(handle) }
        guard let read = dlsym(handle, "IOBluetoothPreferenceGetControllerPowerState"),
              let write = dlsym(handle, "IOBluetoothPreferenceSetControllerPowerState") else { return nil }
        return (unsafeBitCast(read, to: ReadPower.self), unsafeBitCast(write, to: WritePower.self))
    }()

    private struct Operation {
        let token: UUID
        let device: IOBluetoothDevice
        weak var menu: NSMenu?
        var scope: UInt32?
    }

    private let defaults: UserDefaults
    @Published private(set) var enabled: Bool
    @Published private(set) var status = ""
    private var manager: CBCentralManager?
    @Published private var operation: Operation?
    private var changingPower = false
    private var readingPower = false
    private var powerState: Int32?
    private weak var powerSwitch: NSButton?

    init(defaults: UserDefaults) {
        self.defaults = defaults
        enabled = defaults.bool(forKey: "bluetoothControlsEnabled")
        super.init()
        if enabled { startManager() }
    }

    func setEnabled(_ value: Bool) {
        enabled = value
        defaults.set(value, forKey: "bluetoothControlsEnabled")
        operation = nil
        status = ""
        if value { startManager() }
        else { manager?.delegate = nil; manager = nil }
    }

    private func startManager() {
        manager = CBCentralManager(delegate: self, queue: .main, options: [CBCentralManagerOptionShowPowerAlertKey: false])
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central === manager, enabled else { return }
        switch central.state {
        case .poweredOn: status = ""
        case .unauthorized: status = localized("Bluetoothのアクセスが許可されていません")
        case .poweredOff: status = localized("Bluetoothはオフです")
        default: status = localized("Bluetoothを利用できません")
        }
    }

    private var ready: Bool {
        enabled && CBManager.authorization == .allowedAlways && manager?.state == .poweredOn
    }

    var pairedAccessories: [IOBluetoothDevice] {
        guard ready else { return [] }
        return (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? [])
            .filter { $0.deviceClassMajor == kBluetoothDeviceClassMajorAudio || $0.deviceClassMajor == kBluetoothDeviceClassMajorPeripheral }
            .sorted { ($0.nameOrAddress ?? "").localizedStandardCompare($1.nameOrAddress ?? "") == .orderedAscending }
    }

    func addPowerSwitch(to menu: NSMenu) {
        refreshPower()
        guard let power = powerState, power == 0 || power == 1 else { return }
        let title = NSTextField(labelWithString: "Bluetooth")
        title.font = .boldSystemFont(ofSize: 13)
        let toggle = BluetoothPowerSwitch()
        toggle.setButtonType(.pushOnPushOff)
        toggle.isBordered = false
        toggle.title = ""
        toggle.state = power == 1 ? .on : .off
        toggle.target = self
        toggle.action = #selector(setPower)
        toggle.isEnabled = !changingPower && operation == nil
        toggle.setContentHuggingPriority(.required, for: .horizontal)
        toggle.setAccessibilityLabel("Bluetooth")
        powerSwitch = toggle

        let row = NSStackView(views: [title, toggle])
        row.frame = NSRect(x: 0, y: 0, width: 286, height: 34)
        row.autoresizingMask = [.width]
        row.edgeInsets = NSEdgeInsets(top: 0, left: 14, bottom: 0, right: 14)
        row.alignment = .centerY
        row.distribution = .fill
        title.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let item = NSMenuItem()
        item.view = row
        menu.addItem(.separator())
        menu.addItem(item)
    }

    private func refreshPower() {
        guard let api = Self.powerAPI, !changingPower, !readingPower else { return }
        readingPower = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let power = api.read()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.readingPower = false
                guard !self.changingPower else { return }
                self.powerState = power
                if power == 0 || power == 1 {
                    self.powerSwitch?.state = power == 1 ? .on : .off
                    self.powerSwitch?.needsDisplay = true
                }
            }
        }
    }

    @objc private func setPower(_ sender: NSButton) {
        guard let api = Self.powerAPI, !changingPower, operation == nil else { return }
        let power: Int32 = sender.state == .on ? 1 : 0
        changingPower = true
        sender.enclosingMenuItem?.menu?.cancelTracking()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            api.write(power)
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 1) { [weak self] in
                let actual = api.read()
                DispatchQueue.main.async { [weak self] in
                    self?.powerState = actual
                    self?.changingPower = false
                    if actual != power { NSSound.beep() }
                }
            }
        }
    }

    func addOtherDevices(to menu: NSMenu, devices: [IOBluetoothDevice]) {
        guard !devices.isEmpty else { return }
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: localized("その他のBluetooth機器")))
        for device in devices {
            addDevice(device, to: menu, selected: device.isConnected()) { [weak self, weak menu] in
                self?.changeConnection(device, disconnect: device.isConnected(), menu: menu)
            }
        }
    }

    func addAudioDevice(_ device: IOBluetoothDevice, scope: UInt32, route: AudioRouting.ID? = nil, to menu: NSMenu) {
        let connected = device.isConnected()
        let selected = connected && route == AudioRouting.current(scope)
        let disconnect: (() -> Void)? = connected ? { [weak self, weak menu] in
            self?.changeConnection(device, disconnect: true, menu: menu)
        } : nil
        addDevice(device, to: menu, selected: selected, disconnect: disconnect) { [weak self, weak menu] in
            guard let self else { return }
            if device.isConnected(), let route {
                if route == AudioRouting.current(scope) {
                    self.changeConnection(device, disconnect: true, menu: menu)
                } else {
                    if AudioRouting.select(route, scope) { self.cancelPendingSelection(in: scope) }
                    else { NSSound.beep() }
                    menu?.cancelTracking()
                }
            } else {
                self.changeConnection(device, disconnect: false, selectIn: scope, menu: menu)
            }
        }
    }

    private func addDevice(_ device: IOBluetoothDevice, to menu: NSMenu, selected: Bool,
                           disconnect: (() -> Void)? = nil, action: @escaping () -> Void) {
        let title = device.nameOrAddress ?? localized("Bluetooth機器")
        let symbol = Self.deviceSymbol(major: device.deviceClassMajor, minor: device.deviceClassMinor)
        let row = menu.deviceItem(title, symbol: symbol, selected: selected, connected: device.isConnected(),
                                  battery: Self.batteryLevel(for: device), disconnect: disconnect, action: action)
        row.operationObservation = $operation.sink { [weak row] operation in
            row?.updateOperation(busy: operation?.device == device, enabled: operation == nil)
        }
    }

    private static func batteryLevel(for device: IOBluetoothDevice) -> Int? {
        guard device.isConnected() else { return nil }
        // The public device API has no battery accessor. Only read values available on this OS.
        for key in ["batteryPercentSingle", "batteryPercentCombined"] {
            guard device.responds(to: NSSelectorFromString(key)),
                  let level = device.value(forKey: key) as? NSNumber, (1...100).contains(level.intValue) else { continue }
            return level.intValue
        }
        return nil
    }

    static func supportsAudio(_ device: IOBluetoothDevice, scope: UInt32) -> Bool {
        let minor = Int(device.deviceClassMinor)
        if scope == AudioRouting.output, minor != kBluetoothDeviceClassMinorAudioMicrophone { return true }
        if scope == AudioRouting.input {
            switch minor {
            case kBluetoothDeviceClassMinorAudioMicrophone, kBluetoothDeviceClassMinorAudioHeadset,
                 kBluetoothDeviceClassMinorAudioHandsFree, kBluetoothDeviceClassMinorAudioCar,
                 kBluetoothDeviceClassMinorAudioVideoConferencing:
                return true
            default:
                break
            }
        }
        // Use cached profiles to detect a headset microphone even when the device calls itself headphones.
        let profiles = [kBluetoothSDPUUID16ServiceClassHeadset, kBluetoothSDPUUID16ServiceClassHeadset_HS,
                        kBluetoothSDPUUID16ServiceClassHandsFree]
        let supportsVoice = profiles.contains {
            device.getServiceRecord(for: IOBluetoothSDPUUID(uuid16: BluetoothSDPUUID16($0.rawValue))) != nil
        }
        return supportsVoice || (scope == AudioRouting.output && device.getServiceRecord(
            for: IOBluetoothSDPUUID(uuid16: BluetoothSDPUUID16(kBluetoothSDPUUID16ServiceClassAudioSink.rawValue))) != nil)
    }

    static func audioRoute(for device: IOBluetoothDevice, among routes: [AudioRouting.ID],
                           peers: [IOBluetoothDevice]) -> AudioRouting.ID? {
        let bluetoothRoutes = routes.filter { id in
            let type = AudioRouting.read(id, kAudioDevicePropertyTransportType, UInt32(0))
            return type == kAudioDeviceTransportTypeBluetooth || type == kAudioDeviceTransportTypeBluetoothLE
        }
        let address = (device.addressString ?? "").filter(\.isHexDigit).lowercased()
        if address.count == 12, let match = bluetoothRoutes.first(where: { id in
            let uid = AudioRouting.string(id, kAudioDevicePropertyDeviceUID) ?? ""
            return uid.lowercased().replacingOccurrences(of: "-", with: "").replacingOccurrences(of: ":", with: "").contains(address)
        }) {
            return match
        }
        guard device.isConnected(), let name = device.name,
              peers.filter({ $0.isConnected() && $0.name == name }).count == 1 else { return nil }
        let byName = bluetoothRoutes.filter { AudioRouting.string($0, kAudioObjectPropertyName) == name }
        return byName.count == 1 ? byName.first : nil
    }

    private static func deviceSymbol(major: BluetoothDeviceClassMajor, minor: BluetoothDeviceClassMinor) -> String {
        switch Int(major) {
        case kBluetoothDeviceClassMajorAudio:
            switch Int(minor) {
            case kBluetoothDeviceClassMinorAudioHeadphones, kBluetoothDeviceClassMinorAudioHeadset, kBluetoothDeviceClassMinorAudioHandsFree: return "headphones"
            case kBluetoothDeviceClassMinorAudioMicrophone: return "mic.fill"
            case kBluetoothDeviceClassMinorAudioCar: return "car.fill"
            case kBluetoothDeviceClassMinorAudioVideoMonitor, kBluetoothDeviceClassMinorAudioVideoDisplayAndLoudspeaker: return "display"
            default: return "speaker.wave.2.fill"
            }
        case kBluetoothDeviceClassMajorPeripheral:
            switch Int(minor) & 0x30 {
            case kBluetoothDeviceClassMinorPeripheral1Keyboard, kBluetoothDeviceClassMinorPeripheral1Combo: return "keyboard"
            case kBluetoothDeviceClassMinorPeripheral1Pointing: return "computermouse"
            default:
                if [kBluetoothDeviceClassMinorPeripheral2Joystick, kBluetoothDeviceClassMinorPeripheral2Gamepad].contains(Int(minor)) { return "gamecontroller" }
            }
        default: break
        }
        return "antenna.radiowaves.left.and.right"
    }

    func cancelPendingSelection(in scope: UInt32) {
        if operation?.scope == scope { operation?.scope = nil }
    }

    private func changeConnection(_ device: IOBluetoothDevice, disconnect: Bool, selectIn scope: UInt32? = nil, menu: NSMenu?) {
        guard ready, !changingPower, operation == nil else { return }
        let token = UUID()
        operation = Operation(token: token, device: device, menu: menu, scope: scope)
        // Both IOBluetooth calls can block until the remote device replies.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result: IOReturn
            if scope == nil, device.isConnected() != disconnect {
                result = kIOReturnSuccess
            } else {
                result = disconnect ? device.closeConnection() : device.openConnection()
            }
            RunLoop.main.perform(inModes: [.default, .eventTracking]) { [weak self] in
                guard let self, self.operation?.token == token else { return }
                guard self.ready, result == kIOReturnSuccess || device.isConnected() != disconnect else {
                    self.finish(success: false)
                    return
                }
                guard let scope = self.operation?.scope else {
                    self.finish(success: true)
                    return
                }
                self.selectWhenAvailable(device, scope: scope, token: token, deadline: .now() + 10)
            }
        }
    }

    private func selectWhenAvailable(_ device: IOBluetoothDevice, scope: UInt32, token: UUID, deadline: DispatchTime) {
        guard operation?.token == token else { return }
        guard operation?.scope == scope else { finish(success: true); return }
        guard ready, device.isConnected() else { finish(success: false); return }
        if let id = Self.audioRoute(for: device, among: AudioRouting.devices(scope), peers: pairedAccessories) {
            finish(success: AudioRouting.select(id, scope))
        } else if DispatchTime.now() < deadline {
            let timer = Timer(timeInterval: 0.3, repeats: false) { [weak self] _ in
                self?.selectWhenAvailable(device, scope: scope, token: token, deadline: deadline)
            }
            RunLoop.main.add(timer, forMode: .default)
            RunLoop.main.add(timer, forMode: .eventTracking)
        } else {
            finish(success: false)
        }
    }

    private func finish(success: Bool) {
        let menu = operation?.menu
        operation = nil
        menu?.cancelTracking()
        if !success { NSSound.beep() }
    }
}
