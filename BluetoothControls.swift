import AppKit
import AudioToolbox
import CoreBluetooth
import IOBluetooth
import Combine

final class BluetoothControls: NSObject, ObservableObject, CBCentralManagerDelegate {
    private struct Operation {
        let token: UUID
        var scope: UInt32?
    }

    private let defaults: UserDefaults
    @Published private(set) var enabled: Bool
    @Published private(set) var status = ""
    private var manager: CBCentralManager?
    private var operation: Operation?
    private var outcome: String?

    init(defaults: UserDefaults) {
        self.defaults = defaults
        enabled = defaults.bool(forKey: "bluetoothControlsEnabled")
        super.init()
        // A reset privacy decision must be requested again from Settings.
        if enabled {
            if CBManager.authorization == .notDetermined { setEnabled(false) }
            else { startManager() }
        }
    }

    func setEnabled(_ value: Bool) {
        enabled = value
        defaults.set(value, forKey: "bluetoothControlsEnabled")
        operation = nil
        outcome = nil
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

    func addOtherDevices(to menu: NSMenu, devices: [IOBluetoothDevice]) {
        guard enabled else { return }
        let message = ready ? outcome : (status.isEmpty ? localized("Bluetoothの許可を確認中") : status)
        guard !devices.isEmpty || message != nil else { return }
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: localized("その他のBluetooth機器")))
        if let message { menu.detail(message) }
        for device in devices {
            let connected = device.isConnected()
            let title = device.nameOrAddress ?? localized("Bluetooth機器")
            let symbol = Self.deviceSymbol(major: device.deviceClassMajor, minor: device.deviceClassMinor)
            let item = menu.deviceItem(title, symbol: symbol, selected: connected, target: self,
                                       action: #selector(togglePeripheral), value: device)
            item.toolTip = localized(connected ? "クリックして切断" : "クリックして接続")
            if operation != nil { item.action = nil }
        }
    }

    func addAudioDevice(_ device: IOBluetoothDevice, scope: UInt32, to menu: NSMenu) {
        let connected = device.isConnected()
        let title = device.nameOrAddress ?? localized("Bluetooth機器")
        let symbol = Self.deviceSymbol(major: device.deviceClassMajor, minor: device.deviceClassMinor)
        let item = menu.deviceItem(title, symbol: symbol, selected: false, target: self,
                                   action: #selector(connectAudio), value: device)
        let detail = localized(connected ? "接続済み・現在利用できません" : "未接続")
        if #available(macOS 14.4, *) {
            item.subtitle = detail
        } else {
            item.title = "\(title) · \(detail)"
        }
        item.tag = Int(scope)
        if operation != nil { item.action = nil }
        if connected {
            addDisconnectAlternate(for: device, after: item, to: menu)
        } else {
            item.toolTip = localized("クリックして接続")
        }
    }

    func addDisconnectAlternate(for device: IOBluetoothDevice, after item: NSMenuItem, to menu: NSMenu) {
        guard device.isConnected() else { return }
        let name = device.nameOrAddress ?? item.title
        item.toolTip = localized("Optionキーを押すと切断できます")
        let alternate = menu.command(localized("%@ を切断", name), target: self,
                                     action: #selector(disconnectAudio), value: device)
        alternate.image = item.image
        if #available(macOS 27.0, *) { alternate.preferredImageVisibility = .visible }
        alternate.keyEquivalentModifierMask = [.option]
        alternate.isAlternate = true
        if operation != nil { alternate.action = nil }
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

    @objc private func togglePeripheral(_ sender: NSMenuItem) {
        guard let device = sender.representedObject as? IOBluetoothDevice else { return }
        changeConnection(device, disconnect: device.isConnected())
    }

    @objc private func connectAudio(_ sender: NSMenuItem) {
        guard let device = sender.representedObject as? IOBluetoothDevice else { return }
        changeConnection(device, disconnect: false, selectIn: UInt32(sender.tag))
    }

    @objc private func disconnectAudio(_ sender: NSMenuItem) {
        guard let device = sender.representedObject as? IOBluetoothDevice else { return }
        changeConnection(device, disconnect: true)
    }

    func cancelPendingSelection(in scope: UInt32) {
        if operation?.scope == scope { operation?.scope = nil }
    }

    private func changeConnection(_ device: IOBluetoothDevice, disconnect: Bool, selectIn scope: UInt32? = nil) {
        guard ready, operation == nil else { return }
        let token = UUID()
        operation = Operation(token: token, scope: scope)
        let name = device.nameOrAddress ?? localized("Bluetooth機器")
        outcome = localized(disconnect ? "%@ を切断中…" : "%@ に接続中…", name)
        // Both IOBluetooth calls can block until the remote device replies.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result: IOReturn
            if scope == nil, device.isConnected() != disconnect {
                result = kIOReturnSuccess
            } else {
                result = disconnect ? device.closeConnection() : device.openConnection()
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.operation?.token == token else { return }
                guard self.ready, result == kIOReturnSuccess || device.isConnected() != disconnect else {
                    self.finish(localized("機器を操作できませんでした：%@", name))
                    return
                }
                guard let scope = self.operation?.scope else {
                    self.finish(nil)
                    return
                }
                self.selectWhenAvailable(device, scope: scope, token: token, deadline: .now() + 10)
            }
        }
    }

    private func selectWhenAvailable(_ device: IOBluetoothDevice, scope: UInt32, token: UUID, deadline: DispatchTime) {
        guard operation?.token == token else { return }
        guard operation?.scope == scope else { finish(nil); return }
        guard ready, device.isConnected() else { finish(localized("接続が解除されました")); return }
        if let id = Self.audioRoute(for: device, among: AudioRouting.devices(scope), peers: pairedAccessories) {
            let failure = scope == AudioRouting.input ? "入力先を変更できませんでした" : "出力先を変更できませんでした"
            finish(AudioRouting.select(id, scope) ? nil : localized(failure))
        } else if DispatchTime.now() < deadline {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                self?.selectWhenAvailable(device, scope: scope, token: token, deadline: deadline)
            }
        } else {
            finish(localized(scope == AudioRouting.input ? "接続済み・音声入力は利用できません" : "接続済み・音声出力は利用できません"))
        }
    }

    private func finish(_ message: String?) {
        outcome = message
        operation = nil
        if message != nil { NSSound.beep() }
    }
}
