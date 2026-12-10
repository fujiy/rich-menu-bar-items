import AppKit
import AudioToolbox
import CoreBluetooth
import IOBluetooth
import Combine

final class BluetoothControls: NSObject, ObservableObject, CBCentralManagerDelegate {
    private let defaults: UserDefaults
    @Published private(set) var enabled: Bool
    @Published private(set) var status = ""
    private var manager: CBCentralManager?
    private var operation: UUID?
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

    func populate(_ menu: NSMenu) {
        guard ready else {
            menu.detail(status.isEmpty ? localized("Bluetoothの許可を確認中") : status)
            return
        }
        if let outcome { menu.detail(outcome) }
        let devices = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? [])
            .sorted { ($0.nameOrAddress ?? "").localizedStandardCompare($1.nameOrAddress ?? "") == .orderedAscending }
        if devices.isEmpty { menu.detail(localized("ペアリング済みの機器なし")) }
        for device in devices {
            let connected = device.isConnected()
            let title = device.nameOrAddress ?? localized("Bluetooth機器")
            let symbol = Self.deviceSymbol(major: device.deviceClassMajor, minor: device.deviceClassMinor)
            let item = menu.deviceItem(title, symbol: symbol, selected: connected, target: self,
                                       action: #selector(toggleConnection), value: device)
            item.toolTip = localized(connected ? "クリックして切断" : "クリックして接続")
            if operation != nil { item.action = nil }
        }
    }

    static func deviceSymbol(major: BluetoothDeviceClassMajor, minor: BluetoothDeviceClassMinor) -> String {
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
        case kBluetoothDeviceClassMajorPhone: return "iphone"
        case kBluetoothDeviceClassMajorComputer: return minor == kBluetoothDeviceClassMinorComputerLaptop ? "laptopcomputer" : "desktopcomputer"
        case kBluetoothDeviceClassMajorWearable where minor == kBluetoothDeviceClassMinorWearableWristWatch: return "applewatch"
        default: break
        }
        return "antenna.radiowaves.left.and.right"
    }

    @objc private func toggleConnection(_ sender: NSMenuItem) {
        guard ready, operation == nil, let device = sender.representedObject as? IOBluetoothDevice else { return }
        let token = UUID()
        operation = token
        let disconnect = device.isConnected()
        let name = device.nameOrAddress ?? localized("Bluetooth機器")
        outcome = localized(disconnect ? "%@ を切断中…" : "%@ に接続中…", name)
        // Both IOBluetooth calls can block until the remote device replies.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = disconnect ? device.closeConnection() : device.openConnection()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.operation == token else { return }
                guard self.ready, result == kIOReturnSuccess || device.isConnected() != disconnect else {
                    self.finish(localized("機器を操作できませんでした：%@", name))
                    return
                }
                guard !disconnect, device.deviceClassMajor == kBluetoothDeviceClassMajorAudio else {
                    self.finish(nil)
                    return
                }
                self.selectWhenAvailable(device, token: token, deadline: .now() + 10)
            }
        }
    }

    private func selectWhenAvailable(_ device: IOBluetoothDevice, token: UUID, deadline: DispatchTime) {
        guard operation == token else { return }
        guard ready, device.isConnected() else { finish(localized("接続が解除されました")); return }
        let outputs = AudioRouting.devices(AudioRouting.output).filter { id in
            let type = AudioRouting.read(id, kAudioDevicePropertyTransportType, UInt32(0))
            return type == kAudioDeviceTransportTypeBluetooth || type == kAudioDeviceTransportTypeBluetoothLE
        }
        let address = (device.addressString ?? "").filter(\.isHexDigit).lowercased()
        let byAddress = outputs.first { id in
            let uid = AudioRouting.string(id, kAudioDevicePropertyDeviceUID) ?? ""
            return address.count == 12 && uid.lowercased().replacingOccurrences(of: "-", with: "").replacingOccurrences(of: ":", with: "").contains(address)
        }
        let byName = outputs.filter { AudioRouting.string($0, kAudioObjectPropertyName) == device.name }
        if let id = byAddress ?? (byName.count == 1 ? byName.first : nil) {
            finish(AudioRouting.select(id, AudioRouting.output) ? nil : localized("出力先を変更できませんでした"))
        } else if DispatchTime.now() < deadline {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                self?.selectWhenAvailable(device, token: token, deadline: deadline)
            }
        } else {
            finish(localized("接続済み・音声出力は利用できません"))
        }
    }

    private func finish(_ message: String?) {
        outcome = message
        operation = nil
        if message != nil { NSSound.beep() }
    }
}
