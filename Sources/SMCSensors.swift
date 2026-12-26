import Foundation
import IOKit

// Used only on the sampler queue. AppleSMC uses an undocumented, fixed-size message.
final class SMCSensors {
    private static let messageSize = 80
    private static let callSelector: UInt32 = 2
    private enum Command: UInt8 {
        case read = 5, keyAtIndex = 8, keyInfo = 9
    }
    private enum Offset {
        static let key = 0, size = 28, type = 32, result = 40, command = 42, index = 44, bytes = 48
    }

    private var connection: io_connect_t = 0
    private var nextOpen = 0.0
    private var keys: [UInt32]?

    deinit {
        if connection != 0 { IOServiceClose(connection) }
    }

    func temperature(for widget: Widget) -> Double? {
        switch widget {
        case .cpu:
            return firstTemperature(["TCMb", "TC0D", "TC0P"])
                ?? averageTemperature(prefixes:["Tp", "Te"])
        case .gpu:
            return averageTemperature(prefixes:["Tg"])
                ?? firstTemperature(["TG0D", "TGDD", "TG0P"])
        case .battery:
            return firstTemperature(["TB0T", "TB1T", "TB2T"])
        default:
            return nil
        }
    }

    func power(_ key: String) -> Double? {
        guard let value = read(Self.code(key)), value.isFinite, value >= 0 else { return nil }
        return value
    }

    private func firstTemperature(_ names: [String]) -> Double? {
        for name in names {
            if let value = temperature(Self.code(name)) { return value }
        }
        return nil
    }

    private func temperature(_ key: UInt32) -> Double? {
        guard let value = read(key), value.isFinite, value > 0, value <= 125 else { return nil }
        return value
    }

    private func averageTemperature(prefixes: [String]) -> Double? {
        let codes = Set(prefixes.map(Self.code))
        let values = availableKeys().filter { codes.contains($0 >> 16) }.compactMap(temperature)
        guard !values.isEmpty else { return nil }
        return values.reduce(0, +) / Double(values.count)
    }

    private func availableKeys() -> [UInt32] {
        if let keys { return keys }
        guard let count = read(Self.code("#KEY")), (1...8192).contains(count) else { return [] }
        var found: [UInt32] = []
        for index in 0..<UInt32(count) {
            if let data = request(.keyAtIndex, argument:index) {
                found.append(Self.word(data, at:Offset.key))
            }
        }
        if !found.isEmpty, connection != 0 { keys = found }
        return found
    }

    private func open() -> Bool {
        if connection != 0 { return true }
        let now = ProcessInfo.processInfo.systemUptime
        guard now >= nextOpen else { return false }
        nextOpen = now + 30
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return false }
        defer { IOObjectRelease(service) }
        return IOServiceOpen(service, mach_task_self_, 0, &connection) == KERN_SUCCESS
    }

    private func read(_ key: UInt32) -> Double? {
        guard let info = request(.keyInfo, key:key) else { return nil }
        let size = Self.word(info, at:Offset.size)
        guard (1...32).contains(size), let reply = request(.read, key:key, size:size) else { return nil }
        let start = Offset.bytes
        switch (Self.word(info, at:Offset.type), size) {
        case (Self.code("flt "), 4):
            return Double(Float(bitPattern:Self.word(reply, at:start)))
        case (Self.code("sp78"), 2):
            let raw = UInt16(reply[start]) << 8 | UInt16(reply[start + 1])
            return Double(Int16(bitPattern:raw)) / 256
        case (Self.code("ui32"), 4):
            return Double(reply[start..<(start + 4)].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) })
        default:
            return nil
        }
    }

    private func request(_ command: Command, key: UInt32 = 0, size: UInt32 = 0, argument: UInt32 = 0) -> [UInt8]? {
        guard open() else { return nil }
        var input = [UInt8](repeating:0, count:Self.messageSize)
        input[Offset.command] = command.rawValue
        input.withUnsafeMutableBytes {
            $0.storeBytes(of:key.littleEndian, toByteOffset:Offset.key, as:UInt32.self)
            $0.storeBytes(of:size.littleEndian, toByteOffset:Offset.size, as:UInt32.self)
            $0.storeBytes(of:argument.littleEndian, toByteOffset:Offset.index, as:UInt32.self)
        }
        var output = [UInt8](repeating:0, count:Self.messageSize)
        var outputSize = Self.messageSize
        let status = input.withUnsafeBytes { inputBytes in
            output.withUnsafeMutableBytes { outputBytes in
                IOConnectCallStructMethod(connection, Self.callSelector, inputBytes.baseAddress, inputBytes.count,
                                          outputBytes.baseAddress, &outputSize)
            }
        }
        if status != KERN_SUCCESS {
            IOServiceClose(connection)
            connection = 0
            keys = nil
            return nil
        }
        guard outputSize == Self.messageSize, output[Offset.result] == 0 else { return nil }
        return output
    }

    private static func word(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        bytes.withUnsafeBytes { UInt32(littleEndian:$0.loadUnaligned(fromByteOffset:offset, as:UInt32.self)) }
    }

    private static func code(_ key: String) -> UInt32 {
        key.utf8.reduce(0) { ($0 << 8) | UInt32($1) }
    }
}
