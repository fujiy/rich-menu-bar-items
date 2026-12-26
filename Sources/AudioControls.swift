import AppKit
import AudioToolbox
import IOBluetooth

enum AudioRouting {
    typealias ID = AudioObjectID
    static let system = ID(kAudioObjectSystemObject)
    static let global = kAudioObjectPropertyScopeGlobal
    static let output = kAudioDevicePropertyScopeOutput
    static let input = kAudioDevicePropertyScopeInput

    static func read<T>(_ id: ID, _ key: UInt32, _ initial: T, scope: UInt32 = global, element: UInt32 = 0) -> T? {
        var address = AudioObjectPropertyAddress(mSelector: key, mScope: scope, mElement: element)
        var value = initial, size = UInt32(MemoryLayout<T>.size)
        let result = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(id, &address, 0, nil, &size, $0) }
        return result == noErr ? value : nil
    }

    static func writable(_ id: ID, _ key: UInt32, _ scope: UInt32, _ element: UInt32 = 0) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: key, mScope: scope, mElement: element)
        var result = DarwinBoolean(false)
        return AudioObjectIsPropertySettable(id, &address, &result) == noErr && result.boolValue
    }

    static func write<T>(_ id: ID, _ key: UInt32, _ value: T, scope: UInt32 = global, element: UInt32 = 0) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: key, mScope: scope, mElement: element)
        return withUnsafePointer(to: value) {
            AudioObjectSetPropertyData(id, &address, 0, nil, UInt32(MemoryLayout<T>.size), $0) == noErr
        }
    }

    static func ids(_ id: ID, _ key: UInt32, scope: UInt32 = global) -> [ID] {
        var address = AudioObjectPropertyAddress(mSelector: key, mScope: scope, mElement: 0)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var values = [ID](repeating: 0, count: Int(size) / MemoryLayout<ID>.stride)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &values) == noErr else { return [] }
        return Array(values.prefix(Int(size) / MemoryLayout<ID>.stride))
    }

    static func string(_ id: ID, _ key: UInt32) -> String? {
        guard let reference = read(id, key, Optional<Unmanaged<CFString>>.none) else { return nil }
        return reference?.takeRetainedValue() as String?
    }

    static func selector(_ scope: UInt32) -> UInt32 {
        scope == input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice
    }
    static func current(_ scope: UInt32) -> ID {
        read(system, selector(scope), ID(0)) ?? 0
    }
    static func devices(_ scope: UInt32) -> [ID] {
        ids(system, kAudioHardwarePropertyDevices).filter {
            read($0, kAudioDevicePropertyDeviceCanBeDefaultDevice, UInt32(0), scope: scope) == 1
        }
    }
    static func select(_ id: ID, _ scope: UInt32) -> Bool {
        write(system, selector(scope), id)
    }

    static func deviceSymbol(_ id: ID, scope: UInt32) -> String {
        let transport = read(id, kAudioDevicePropertyTransportType, UInt32(0))
        switch transport {
        case kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate, kAudioDeviceTransportTypeAutoAggregate:
            return "waveform"
        case kAudioDeviceTransportTypeContinuityCaptureWired, kAudioDeviceTransportTypeContinuityCaptureWireless:
            return "iphone"
        case kAudioDeviceTransportTypeAirPlay:
            return "airplayaudio"
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort:
            return "display"
        default:
            break
        }
        let terminals: [UInt32] = ids(id, kAudioDevicePropertyStreams, scope: scope).compactMap {
            read($0, kAudioStreamPropertyTerminalType, UInt32(0))
        }
        // Some drivers report USB Audio terminal codes rather than Core Audio FourCCs.
        if terminals.contains(kAudioStreamTerminalTypeHeadphones) || terminals.contains(kAudioStreamTerminalTypeHeadsetMicrophone)
            || terminals.contains(0x0302) || terminals.contains(0x0402) { return "headphones" }
        if scope == input { return "mic.fill" }
        if terminals.contains(kAudioStreamTerminalTypeDisplayPort) || terminals.contains(kAudioStreamTerminalTypeHDMI) { return "display" }
        if terminals.contains(kAudioStreamTerminalTypeLine) { return "cable.connector" }
        return "speaker.wave.2.fill"
    }

    struct Volume {
        let device: ID
        let key: UInt32
        let elements: [UInt32]
        let level: Float?
        let muted: Bool
        var canSet: Bool { !elements.isEmpty && elements.allSatisfy { writable(device, key, output, $0) } }
        var canMute: Bool { writable(device, kAudioDevicePropertyMute, output) }

        init(_ id: ID) {
            device = id
            muted = read(id, kAudioDevicePropertyMute, UInt32(0), scope: output) == 1
            for property in [kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyVolumeScalar] {
                if let value = read(id, property, Float(0), scope: output) {
                    key = property; elements = [0]; level = value
                    return
                }
            }
            key = kAudioDevicePropertyVolumeScalar
            let channels = [UInt32(1), 2].compactMap { channel in
                read(id, kAudioDevicePropertyVolumeScalar, Float(0), scope: output, element: channel).map { (channel, $0) }
            }
            elements = channels.map { $0.0 }
            level = channels.isEmpty ? nil : channels.reduce(0) { $0 + $1.1 } / Float(channels.count)
        }

        func set(_ value: Float) -> Bool {
            guard device == current(output), canSet else { return false }
            for element in elements {
                guard write(device, key, value, scope: output, element: element) else { return false }
            }
            return !muted || value == 0 || !canMute || setMuted(false)
        }

        func setMuted(_ mute: Bool) -> Bool {
            device == current(output) && write(device, kAudioDevicePropertyMute, UInt32(mute ? 1 : 0), scope: output)
        }
    }
}

extension NSMenu {
    @discardableResult
    func command(_ title: String, target: AnyObject, action: Selector, value: Any? = nil) -> NSMenuItem {
        let item = addItem(withTitle: title, action: action, keyEquivalent: "")
        item.target = target
        item.representedObject = value
        return item
    }
    @discardableResult
    func deviceItem(_ title: String, symbol: String, selected: Bool, connected: Bool = true, battery: Int? = nil,
                    trailingSymbol: String? = nil, disconnect: (() -> Void)? = nil, action: (() -> Void)? = nil) -> SoundDeviceMenuRow {
        let item = NSMenuItem(title: title, action: action == nil ? nil : #selector(SoundDeviceMenuRow.activate), keyEquivalent: "")
        item.setAccessibilityValue(NSNumber(value: selected))
        let size = NSSize(width: 22, height: 22)
        item.image = NSImage(size: size, flipped: false) { bounds in
            let background = selected ? NSColor.systemBlue : NSColor.labelColor.withAlphaComponent(0.09)
            background.setFill()
            NSBezierPath(ovalIn: bounds).fill()
            let color = selected ? NSColor.white : NSColor.secondaryLabelColor
            let config = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
                .applying(.init(paletteColors: [color]))
            if let glyph = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config) {
                let scale = min(1, 15 / glyph.size.width, 15 / glyph.size.height)
                let width = glyph.size.width * scale, height = glyph.size.height * scale
                let frame = NSRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2, width: width, height: height)
                // The visible headphones glyph sits slightly low and left in its image frame.
                glyph.draw(in: symbol == "headphones" ? frame.offsetBy(dx: 0.5, dy: 0.5) : frame)
            }
            return true
        }
        let row = SoundDeviceMenuRow(item: item, connected: connected, battery: battery, trailingSymbol: trailingSymbol,
                                     action: action, disconnect: disconnect)
        item.view = row
        item.target = row
        addItem(item)
        return row
    }
    func detail(_ title: String) {
        addItem(withTitle: title, action: nil, keyEquivalent: "")
    }
}

private final class MenuVolumeSliderCell: NSSliderCell {
    override func drawBar(inside rect: NSRect, flipped: Bool) {
        super.drawBar(inside: rect, flipped: flipped)
        guard isEnabled, doubleValue > minValue else { return }

        // AppKit draws the track inactive in menu windows.
        let rightToLeft = controlView?.userInterfaceLayoutDirection == .rightToLeft
        let start = rightToLeft ? rect.maxX : rect.minX
        let end = doubleValue == maxValue
            ? (rightToLeft ? rect.minX : rect.maxX)
            : knobRect(flipped: flipped).midX
        let fill = NSRect(x: min(start, end), y: rect.minY, width: abs(end - start), height: rect.height)

        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).addClip()
        NSColor.controlAccentColor.setFill()
        NSBezierPath.fill(fill)
        NSGraphicsContext.restoreGraphicsState()
    }
}

private final class VolumeMenuView: NSStackView {
    private static let speakerConfiguration = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
    private let device: AudioRouting.ID
    private let mute = NSButton()
    private let slider = NSSlider()

    init(volume: AudioRouting.Volume) {
        device = volume.device
        super.init(frame: NSRect(x: 0, y: 0, width: 286, height: 59))
        orientation = .vertical
        alignment = .leading
        edgeInsets = NSEdgeInsets(top: 4, left: 14, bottom: 4, right: 14)
        autoresizingMask = [.width]
        spacing = 4

        let title = NSTextField(labelWithString: localized("サウンド"))
        title.font = .boldSystemFont(ofSize: 14)

        mute.setButtonType(.pushOnPushOff)
        mute.imagePosition = .imageOnly
        mute.isBordered = false
        mute.contentTintColor = .secondaryLabelColor
        mute.target = self
        mute.action = #selector(toggleMute)
        mute.setAccessibilityLabel(localized("ミュート"))
        mute.widthAnchor.constraint(equalToConstant: 22).isActive = true

        slider.cell = MenuVolumeSliderCell()
        slider.minValue = 0
        slider.maxValue = 1
        slider.isContinuous = true
        slider.target = self
        slider.action = #selector(changeVolume)
        slider.setAccessibilityLabel(localized("音量"))
        slider.heightAnchor.constraint(equalToConstant: 30).isActive = true

        let maxVolume = NSImageView()
        maxVolume.image = NSImage(systemSymbolName: "speaker.wave.3.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(Self.speakerConfiguration)
        maxVolume.contentTintColor = .secondaryLabelColor
        maxVolume.setAccessibilityElement(false)
        maxVolume.widthAnchor.constraint(equalToConstant: 23).isActive = true

        let controls = NSStackView(views: [mute, slider, maxVolume])
        controls.alignment = .centerY
        controls.spacing = 6
        addArrangedSubview(title)
        addArrangedSubview(controls)
        controls.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -edgeInsets.right).isActive = true
        update(volume)
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func update(_ volume: AudioRouting.Volume) {
        let level = volume.muted ? 0 : Double(volume.level ?? 0)
        let symbol = volume.muted ? "speaker.slash.fill" : "speaker.fill"
        mute.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(Self.speakerConfiguration)
        mute.state = volume.muted ? .on : .off
        mute.isEnabled = volume.canMute
        slider.doubleValue = level
        slider.isEnabled = volume.canSet
    }

    var didEdit: (() -> Void)?

    @objc private func changeVolume(_ sender: NSSlider) {
        if !AudioRouting.Volume(device).set(sender.floatValue) { NSSound.beep() }
        update(AudioRouting.Volume(device))
        didEdit?()
    }

    @objc private func toggleMute() {
        let volume = AudioRouting.Volume(device)
        if !volume.setMuted(!volume.muted) { NSSound.beep() }
        update(AudioRouting.Volume(device))
        didEdit?()
    }
}

final class AudioControls: NSObject {
    let bluetooth: BluetoothControls
    init(bluetooth: BluetoothControls) { self.bluetooth = bluetooth }

    var outputChanged: (() -> Void)?
    private var observed: AudioObjectID = 0
    private var route = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: AudioRouting.global, mElement: 0)
    private var property = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertySelectorWildcard,
        mScope: AudioRouting.output, mElement: kAudioObjectPropertyElementWildcard)
    private lazy var routeListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        self?.observeOutput()
        self?.outputChanged?()
    }
    private lazy var listener: AudioObjectPropertyListenerBlock = { [weak self] count, addresses in
        for address in UnsafeBufferPointer(start: addresses, count: Int(count)) {
            switch address.mSelector {
            case kAudioDevicePropertyMute, kAudioDevicePropertyVolumeScalar,
                 kAudioHardwareServiceDeviceProperty_VirtualMainVolume:
                self?.outputChanged?()
                return
            default: continue
            }
        }
    }

    func startObserving() {
        AudioObjectAddPropertyListenerBlock(AudioRouting.system, &route, .main, routeListener)
        observeOutput()
    }

    private func stopObservingDevice() {
        guard observed != 0 else { return }
        AudioObjectRemovePropertyListenerBlock(observed, &property, .main, listener)
        observed = 0
    }

    func observeOutput() {
        let device = AudioRouting.current(AudioRouting.output)
        guard device != observed else { return }
        stopObservingDevice()
        if device != 0, AudioObjectAddPropertyListenerBlock(device, &property, .main, listener) == noErr {
            observed = device
        }
    }

    deinit {
        AudioObjectRemovePropertyListenerBlock(AudioRouting.system, &route, .main, routeListener)
        stopObservingDevice()
    }

    func populate(_ menu: NSMenu) {
        menu.showsStateColumn = false
        let output = AudioRouting.current(AudioRouting.output)
        let volume = AudioRouting.Volume(output)
        let control = NSMenuItem()
        let view = VolumeMenuView(volume: volume)
        view.didEdit = outputChanged
        control.view = view
        menu.addItem(control)
        if !volume.canSet { menu.detail(localized("出力機器側で音量調整")) }
        let accessories = bluetooth.pairedAccessories
        let audioDevices = accessories.filter { $0.deviceClassMajor == kBluetoothDeviceClassMajorAudio }
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: localized("出力先")))
        addDevices(to: menu, scope: AudioRouting.output, bluetoothDevices: audioDevices)
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: localized("入力先")))
        addDevices(to: menu, scope: AudioRouting.input, bluetoothDevices: audioDevices)
        bluetooth.addPowerSwitch(to: menu)
        bluetooth.addOtherDevices(to: menu, devices: accessories.filter {
            $0.deviceClassMajor == kBluetoothDeviceClassMajorPeripheral
        })
        menu.addItem(.separator())
        addSystemSettings(to: menu, title: "サウンド設定…", pane: "com.apple.Sound-Settings.extension")
        addSystemSettings(to: menu, title: "Bluetooth設定…", pane: "com.apple.BluetoothSettings")
    }

    private func addDevices(to menu: NSMenu, scope: UInt32, bluetoothDevices: [IOBluetoothDevice]) {
        let devices = AudioRouting.devices(scope)
        let current = AudioRouting.current(scope)
        var pairedByRoute: [AudioRouting.ID: IOBluetoothDevice] = [:]
        var withoutRoute: [IOBluetoothDevice] = []
        for device in bluetoothDevices {
            if let route = BluetoothControls.audioRoute(for: device, among: devices, peers: bluetoothDevices) {
                pairedByRoute[route] = device
            } else if BluetoothControls.supportsAudio(device, scope: scope) {
                withoutRoute.append(device)
            }
        }

        let initialCount = menu.items.count
        for id in devices {
            if let paired = pairedByRoute[id] {
                bluetooth.addAudioDevice(paired, scope: scope, route: id, to: menu)
                continue
            }
            guard let name = AudioRouting.string(id, kAudioObjectPropertyName) else { continue }
            menu.deviceItem(name, symbol: AudioRouting.deviceSymbol(id, scope: scope), selected: id == current, action: { [weak self, weak menu] in
                menu?.cancelTracking()
                guard AudioRouting.select(id, scope) else { NSSound.beep(); return }
                self?.bluetooth.cancelPendingSelection(in: scope)
            })
        }
        for device in withoutRoute {
            bluetooth.addAudioDevice(device, scope: scope, to: menu)
        }
        if menu.items.count == initialCount { menu.detail(localized("利用可能な機器なし")) }
    }

    func addSystemSettings(to menu: NSMenu, title: String, pane: String) {
        menu.command(localized(title), target: self, action: #selector(openSettings), value: pane)
    }
    @objc private func openSettings(_ sender: NSMenuItem) {
        guard let pane = sender.representedObject as? String, let url = URL(string: "x-apple.systempreferences:" + pane) else { return }
        NSWorkspace.shared.open(url)
    }
}
