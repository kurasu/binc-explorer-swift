import Binc
import Foundation

/// The types of values that can be typed or chosen, with the names that all tools of binc use
public enum ValueType: String, CaseIterable, Identifiable, Sendable {
    case string, bool, time, uuid, reference
    case i64, decimal, f64
    case u8, u16, u24, u32, u64, i8, i16, i24, i32, f32
    case image, binary

    public var id: Self { self }

    public var title: String {
        switch self {
        case .string: "Text"
        case .bool: "Yes or no"
        case .time: "Time"
        case .uuid: "UUID"
        case .reference: "Reference to a node"
        case .i64: "Whole number"
        case .decimal: "Exact number, such as money"
        case .f64: "Number"
        case .f32: "Number, 32 bits"
        case .image: "Image"
        case .binary: "Binary data"
        default: "Whole number, \(rawValue.dropFirst()) bits\(rawValue.first == "u" ? ", not negative" : "")"
        }
    }

    public var isNumber: Bool { !([.string, .bool, .time, .uuid, .reference, .image, .binary] as Set).contains(self) }

    /// Whether it is stored as a whole number
    public var isWhole: Bool { isNumber && ![.f32, .f64].contains(self) }

    /// Whether a value of this type is chosen instead of typed
    public var isChosen: Bool { self == .reference || self == .image || self == .binary }

    /// The type of a value, or `nil` if values like this can't be typed
    public init?(_ value: Value) {
        switch value {
        case .string: self = .string
        case .bool: self = .bool
        case .time: self = .time
        case .uuid: self = .uuid
        case .reference: self = .reference
        case .uint8: self = .u8
        case .uint16: self = .u16
        case .uint24: self = .u24
        case .uint32: self = .u32
        case .uint64: self = .u64
        case .int8: self = .i8
        case .int16: self = .i16
        case .int24: self = .i24
        case .int32: self = .i32
        case .int64: self = .i64
        case .float: self = .f32
        case .double: self = .f64
        case .image: self = .image
        case .data: self = .binary
        case .array, .text: return nil
        }
    }

    /// How many digits an exact number gets behind the point, if the attribute is new
    public static func digits(for text: String) -> Int {
        let text = text.trimmingCharacters(in: .whitespaces)
        return max(2, text.firstIndex(of: ".").map { text.distance(from: $0, to: text.endIndex) - 1 } ?? 0)
    }

    /// An exact number as the whole one that is stored: 20 is 2000 if two digits are behind the point
    private static func withoutPoint(_ text: String, _ digits: Int) throws(TypingError) -> String {
        let number = text.drop { $0 == "-" }
        let parts = number.split(separator: ".", omittingEmptySubsequences: false)
        guard text.count - number.count <= 1, 1...2 ~= parts.count, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { ("0"..."9").contains($0) } }) else {
            throw "“\(text)” is not a number"
        }
        let behind = parts.count > 1 ? parts[1] : ""
        guard behind.count <= digits else { throw "“\(text)” has more than \(digits) digit\(digits == 1 ? "" : "s") behind the point" }
        return (number.count < text.count ? "-" : "") + parts[0] + behind + String(repeating: "0", count: digits - behind.count)
    }

    /// A text as a value of this type. With `digits`, a whole number has that many behind the point.
    public func read(_ text: String, digits: Int = 0) throws(TypingError) -> Value {
        // Every character of a text counts
        if self == .string { return .string(text) }
        let text = text.trimmingCharacters(in: .whitespaces)
        if digits > 0, isWhole {
            let whole = try Self.withoutPoint(text, digits)
            do throws(TypingError) { return try read(whole) } catch { throw "“\(text)” is too large here" }
        }
        func integer<T: FixedWidthInteger>(_ make: (T) -> Value) throws(TypingError) -> Value {
            // "+5" is a number for Swift
            guard !text.hasPrefix("+"), let number = T(text) else {
                throw "“\(text)” is not a whole number from \(T.min) to \(T.max)"
            }
            return make(number)
        }
        switch self {
        case .string: return .string(text)
        case .bool:
            guard let value = Bool(text) else { throw "“\(text)” is not true or false" }
            return .bool(value)
        case .time:
            do throws(TypingError) { return .time(try Time(text: text)) } catch { throw "“\(text)” is \(error.message)" }
        case .uuid:
            guard let value = UUID(uuidString: text) else { throw "“\(text)” is not a UUID" }
            return .uuid(value)
        case .u8: return try integer(Value.uint8)
        case .u16: return try integer(Value.uint16)
        case .u24:
            guard let number = UInt32(text), let value = UInt24(exactly: number) else {
                throw "“\(text)” is not a whole number from 0 to 16777215"
            }
            return .uint24(value)
        case .u32: return try integer(Value.uint32)
        case .u64: return try integer(Value.uint64)
        case .i8: return try integer(Value.int8)
        case .i16: return try integer(Value.int16)
        case .i24:
            guard let number = Int32(text), let value = Int24(exactly: number) else {
                throw "“\(text)” is not a whole number from -8388608 to 8388607"
            }
            return .int24(value)
        case .i32: return try integer(Value.int32)
        case .i64, .decimal: return try integer(Value.int64)
        case .f32:
            guard let number = Float(text), !text.lowercased().hasPrefix("0x") else { throw "“\(text)” is not a number" }
            return .float(number)
        case .f64:
            guard let number = Double(text), !text.lowercased().hasPrefix("0x") else { throw "“\(text)” is not a number" }
            return .double(number)
        case .reference, .image, .binary: throw "This can't be typed"
        }
    }
}

extension Value {
    /// Whether a unit means something for this
    public var canHaveUnit: Bool {
        if case .array = self { return true }
        return ValueType(self)?.isNumber ?? false
    }

    /// The value as people read it, where `digits` of a whole number are behind the point, as `digits` of its attribute says
    public func shown(digits: Int) -> String {
        guard digits > 0, ValueType(self)?.isWhole == true else { return description }
        let isNegative = description.hasPrefix("-")
        let all = description.dropFirst(isNegative ? 1 : 0)
        let text = String(repeating: "0", count: max(0, digits + 1 - all.count)) + all
        return (isNegative ? "-" : "") + text.dropLast(digits) + "." + text.suffix(digits)
    }

    public var isImage: Bool { if case .image = self { true } else { false } }
}

extension Node {
    /// Set an attribute to what is stored. If it has a unit, or digits behind the point, those are written as well: if two people change it
    /// at once, the later one wins with the number and the unit.
    public func setKeepingUnit(_ name: String, to value: Value) throws {
        let unit = unit(of: name)
        if value.canHaveUnit, unit != nil || digits(of: name) > 0 {
            try set(name, to: value, unit: unit)
        } else {
            try set(name, to: value)
        }
    }
}

/// What numbers are measured in, as people write it
public enum Unit {
    /// Units of UCUM whose codes are not what people write. All others, and money, are shown as they are.
    private static let symbols = [
        "Cel": "°C", "[degF]": "°F", "deg": "°", "Ohm": "Ω", "um": "µm", "us": "µs", "ug": "µg", "m2": "m²", "m3": "m³",
    ]

    public static func shown(_ unit: String) -> String { symbols[unit] ?? unit }
}
