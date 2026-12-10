import AppKit
import AudioToolbox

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
    func deviceItem(_ title: String, symbol: String, selected: Bool, target: AnyObject, action: Selector, value: Any) -> NSMenuItem {
        let item = command(title, target: target, action: action, value: value)
        item.setAccessibilityValue(NSNumber(value: selected))
        let size = NSSize(width: 22, height: 22)
        let badge = NSImage(size: size, flipped: false) { bounds in
            let background = selected ? NSColor.systemBlue : NSColor.labelColor.withAlphaComponent(0.12)
            background.setFill()
            NSBezierPath(ovalIn: bounds).fill()
            let color = selected ? NSColor.white : NSColor.labelColor
            let config = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
                .applying(.init(paletteColors: [color]))
            if let glyph = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config) {
                let scale = min(1, 15 / glyph.size.width, 15 / glyph.size.height)
                let width = glyph.size.width * scale, height = glyph.size.height * scale
                glyph.draw(in: NSRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2, width: width, height: height))
            }
            return true
        }
        let attachment = NSTextAttachment()
        attachment.image = badge
        attachment.bounds = NSRect(x: 0, y: -6, width: size.width, height: size.height)
        let label = NSMutableAttributedString(attachment: attachment)
        label.append(NSAttributedString(string: "  " + title))
        item.attributedTitle = label
        item.setAccessibilityLabel(title)
        return item
    }
    func detail(_ title: String) {
        addItem(withTitle: title, action: nil, keyEquivalent: "")
    }
    func group(_ title: String) -> NSMenu {
        let item = addItem(withTitle: title, action: nil, keyEquivalent: "")
        let child = NSMenu(title: title)
        item.submenu = child
        return child
    }
}

final class AudioControls: NSObject {
    let bluetooth: BluetoothControls
    init(bluetooth: BluetoothControls) { self.bluetooth = bluetooth }

    func populate(_ menu: NSMenu) {
        let output = AudioRouting.current(AudioRouting.output)
        let volume = AudioRouting.Volume(output)
        menu.addItem(.sectionHeader(title: localized("サウンド")))
        let row = NSStackView()
        row.frame = NSRect(x: 0, y: 0, width: 252, height: 32)
        row.edgeInsets = NSEdgeInsets(top: 2, left: 14, bottom: 2, right: 16)
        row.autoresizingMask = [.width]
        row.spacing = 8
        let mute = NSButton(image: NSImage(systemSymbolName: volume.muted ? "speaker.slash.fill" : AudioRouting.deviceSymbol(volume.device, scope: AudioRouting.output), accessibilityDescription: localized("消音"))!, target: self, action: #selector(toggleMute))
        mute.isBordered = false
        mute.tag = Int(output)
        mute.isEnabled = volume.canMute
        mute.setAccessibilityLabel(localized("消音"))
        let slider = NSSlider(value: volume.muted ? 0 : Double(volume.level ?? 0), minValue: 0, maxValue: 1, target: self, action: #selector(changeVolume))
        slider.tag = Int(output)
        slider.isContinuous = true
        slider.isEnabled = volume.canSet
        slider.setAccessibilityLabel(localized("音量"))
        row.addArrangedSubview(mute)
        row.addArrangedSubview(slider)
        let control = NSMenuItem()
        control.view = row
        menu.addItem(control)
        if !volume.canSet { menu.detail(localized("出力機器側で音量調整")) }
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: localized("出力先")))
        addDevices(to: menu, scope: AudioRouting.output)
        addDevices(to: menu.group(localized("入力先")), scope: AudioRouting.input)
        if bluetooth.enabled { bluetooth.populate(menu.group(localized("Bluetooth機器"))) }
        menu.addItem(.separator())
        addSystemSettings(to: menu, title: "サウンド設定…", pane: "com.apple.Sound-Settings.extension")
        addSystemSettings(to: menu, title: "Bluetooth設定…", pane: "com.apple.BluetoothSettings")
    }

    private func addDevices(to menu: NSMenu, scope: UInt32) {
        let devices = AudioRouting.devices(scope)
        let current = AudioRouting.current(scope)
        let initialCount = menu.items.count
        for id in devices {
            guard let name = AudioRouting.string(id, kAudioObjectPropertyName) else { continue }
            let item = menu.deviceItem(name, symbol: AudioRouting.deviceSymbol(id, scope: scope), selected: id == current,
                                       target: self, action: #selector(selectDevice), value: id)
            item.tag = Int(scope)
        }
        if menu.items.count == initialCount { menu.detail(localized("利用可能な機器なし")) }
    }

    @objc private func selectDevice(_ item: NSMenuItem) {
        guard let id = item.representedObject as? UInt32, AudioRouting.select(id, UInt32(item.tag)) else { NSSound.beep(); return }
    }
    @objc private func changeVolume(_ sender: NSSlider) {
        let volume = AudioRouting.Volume(UInt32(sender.tag))
        if !volume.set(sender.floatValue) { sender.doubleValue = Double(volume.level ?? 0); NSSound.beep() }
        if let mute = (sender.superview as? NSStackView)?.arrangedSubviews.first as? NSButton {
            updateRow(mute)
        }
    }
    private func updateRow(_ button: NSButton) {
        let volume = AudioRouting.Volume(UInt32(button.tag))
        button.image = NSImage(systemSymbolName: volume.muted ? "speaker.slash.fill" : AudioRouting.deviceSymbol(volume.device, scope: AudioRouting.output), accessibilityDescription: localized("消音"))
        if let slider = (button.superview as? NSStackView)?.arrangedSubviews.last as? NSSlider {
            slider.doubleValue = volume.muted ? 0 : Double(volume.level ?? 0)
        }
    }
    @objc private func toggleMute(_ sender: NSButton) {
        let volume = AudioRouting.Volume(UInt32(sender.tag))
        if !volume.setMuted(!volume.muted) { NSSound.beep() }
        updateRow(sender)
    }

    func addSystemSettings(to menu: NSMenu, title: String, pane: String) {
        menu.command(localized(title), target: self, action: #selector(openSettings), value: pane)
    }
    @objc private func openSettings(_ sender: NSMenuItem) {
        guard let pane = sender.representedObject as? String, let url = URL(string: "x-apple.systempreferences:" + pane) else { return }
        NSWorkspace.shared.open(url)
    }
}
