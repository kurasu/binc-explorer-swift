import Binc
import Foundation

/// An array as a table, of which only the wanted part is read, because it can be larger than the memory. The last two dimensions are the
/// rows and columns, and `layer` says where in the others. One dimension is a list from top to bottom.
public struct ArrayTable {
    public let array: NDArray
    /// One index for each dimension before the last two
    public let layer: [Int]
    public let rows, columns: Int
    /// How many digits of whole numbers are behind the point
    public let digits: Int

    /// A layer that isn't there any more becomes the last one
    public init(_ array: NDArray, layer: [Int] = [], digits: Int = 0) {
        let shape = array.shape
        let others = shape.dropLast(2)
        self.array = array
        self.digits = digits
        self.layer = others.enumerated().map { index, size in max(0, min(layer.indices.contains(index) ? layer[index] : 0, size - 1)) }
        let isEmpty = others.contains(0)
        rows = isEmpty ? 0 : shape[max(0, shape.count - 2)]
        columns = isEmpty ? 0 : shape.count > 1 ? shape[shape.count - 1] : 1
    }

    public var isList: Bool { array.shape.count == 1 }
    public var rowAxis: Int { max(0, array.shape.count - 2) }

    private func position(_ row: Int, _ column: Int) -> [Int] { layer + (isList ? [row] : [row, column]) }

    /// The elements in a part, row by row
    public func elements(rows: Range<Int>, columns: Range<Int>) -> [[Value]] {
        let (rows, columns) = (rows.clamped(to: 0..<self.rows), columns.clamped(to: 0..<self.columns))
        if rows.isEmpty || columns.isEmpty { return [] }
        let shape = layer.map { _ in 1 } + (isList ? [rows.count] : [rows.count, columns.count])
        guard let all = try? array.part(at: position(rows.lowerBound, columns.lowerBound), shape: shape).elements(as: Value.self) else { return [] }
        return stride(from: 0, to: all.count, by: columns.count).map { Array(all[$0..<$0 + columns.count]) }
    }

    public func element(_ row: Int, _ column: Int) -> Value? { elements(rows: row..<row + 1, columns: column..<column + 1).first?.first }

    /// An element with all its digits
    public func text(_ element: Value) -> String { element.shown(digits: digits) }

    /// An element as it is shown in the table. Long fractions are rounded, and never cut, because that could hide the exponent.
    public func short(_ element: Value) -> String {
        let text = self.text(element)
        return switch element {
        case .float(let value) where text.count > 12: String(format: "%.6g", value)
        case .double(let value) where text.count > 12: String(format: "%.6g", value)
        default: text
        }
    }

    /// What somebody has typed, as an array with this element only
    private func read(_ text: String) throws -> NDArray {
        let type: ValueType = switch array.elementType {
        case .bool: .bool
        case .uint8: .u8
        case .uint16: .u16
        case .uint24: .u24
        case .uint32: .u32
        case .uint64: .u64
        case .int8: .i8
        case .int16: .i16
        case .int24: .i24
        case .int32: .i32
        case .int64: .i64
        case .float16, .float: .f32
        case .double: .f64
        }
        func make(_ element: some NDArrayContent) throws -> NDArray {
            do { return try NDArray([element], of: array.elementType) } catch { throw "“\(text)” is too large for \(array.elementType)" as TypingError }
        }
        let one: NDArray = switch try type.read(text, digits: digits) {
        case .bool(let value): try make(value)
        case .uint8(let value): try make(value)
        case .uint16(let value): try make(value)
        case .uint24(let value): try make(value.rawValue)
        case .uint32(let value): try make(value)
        case .uint64(let value): try make(value)
        case .int8(let value): try make(value)
        case .int16(let value): try make(value)
        case .int24(let value): try make(value.rawValue)
        case .int32(let value): try make(value)
        case .int64(let value): try make(value)
        case .float(let value): try make(value)
        case .double(let value): try make(value)
        default: throw "This can't be typed" as TypingError
        }
        return try NDArray(array.elementType, shape: array.shape.map { _ in 1 }, data: one.data)
    }

    // MARK: Changing it

    /// Inserting and removing copies the array, which needs its size in memory
    public static let mostToMove = 20_000_000
    public var canMove: Bool { array.count <= Self.mostToMove }

    /// The array in the document, if it still has the size that is on the screen. Otherwise a row could be another one.
    private func target(_ node: Node, _ name: String) throws -> EditableArray {
        let target = node.array(name)
        guard let now = target.value, now.shape == array.shape, now.elementType == array.elementType else {
            throw "Somebody else has changed the size of the array, so this wasn’t done" as TypingError
        }
        return target
    }

    public func set(_ row: Int, _ column: Int, to text: String, in node: Node, _ name: String) throws {
        let element = try read(text)
        try target(node, name).update(at: position(row, column), with: element)
    }

    /// New rows or columns are 0, in all layers
    public func insert(at index: Int, isRow: Bool, in node: Node, _ name: String) throws {
        guard canMove else { throw "The array is too large for this" as TypingError }
        var shape = array.shape
        let axis = isRow ? rowAxis : rowAxis + 1
        shape[axis] = 1
        try target(node, name).insert(NDArray(array.elementType, shape: shape), at: index, axis: axis)
    }

    public func remove(at index: Int, isRow: Bool, in node: Node, _ name: String) throws {
        guard canMove else { throw "The array is too large for this" as TypingError }
        try target(node, name).remove(index..<index + 1, axis: isRow ? rowAxis : rowAxis + 1)
    }
}

extension NDArray {
    /// An array is shown as a picture if it has rows, columns, and 1 (grey), 3 (RGB) or 4 (RGBA) channels of bytes. The file doesn't say
    /// that it is one.
    public var isPicture: Bool { elementType == .uint8 && shape.count == 3 && [1, 3, 4].contains(shape[2]) && shape[0] > 0 && shape[1] > 0 }

    /// The pixels with 4 bytes each: red, green, blue, and alpha that is not multiplied. A width or height above `largest` is made smaller.
    public func pixels(largest: Int) -> (width: Int, height: Int, rgba: Data)? {
        guard isPicture else { return nil }
        let (height, width, channels) = (shape[0], shape[1], shape[2])
        let step = (max(height, width) + largest - 1) / largest
        var rgba = Data()
        for y in stride(from: 0, to: height, by: step) {
            // Only one row at a time, because an array can be larger than the memory
            guard let row = try? part(at: [y, 0, 0], shape: [1, width, channels]).data else { return nil }
            row.withUnsafeBytes { row in
                for x in stride(from: 0, to: width, by: step) {
                    let pixel = x * channels
                    if channels == 1 {
                        rgba.append(contentsOf: [row[pixel], row[pixel], row[pixel], 255])
                    } else {
                        rgba.append(contentsOf: [row[pixel], row[pixel + 1], row[pixel + 2], channels == 4 ? row[pixel + 3] : 255])
                    }
                }
            }
        }
        return ((width + step - 1) / step, (height + step - 1) / step, rgba)
    }
}

/// The image in a file. The error says what the file is instead, whatever its name is.
public func readImage(_ data: Data) throws(TypingError) -> EncodedImage {
    if let image = EncodedImage(data) { return image }
    let found: String
    let brand = String(decoding: data.dropFirst(8).prefix(4), as: UTF8.self)
    if data.isEmpty {
        found = "is empty"
    } else if data.dropFirst(4).starts(with: "ftyp".utf8) {
        found = ["avif", "avis"].contains(brand) ? "is an AVIF image"
            : ["heic", "heix", "heim", "heis", "mif1", "msf1"].contains(brand) ? "is a HEIC image" : "is a video, or an image that isn't known here"
    } else if data.starts(with: [0x49, 0x49, 42, 0]) || data.starts(with: [0x4D, 0x4D, 0, 42]) {
        found = "is a TIFF or raw image"
    } else if data.starts(with: "%PDF".utf8) {
        found = "is a PDF"
    } else {
        found = "isn't an image that is known here"
    }
    throw "The file \(found). It has to be a PNG, JPEG, GIF or WebP image."
}
