import Binc
import Foundation

/// The first rows and columns of an array. With more than two dimensions, the others are 0.
public struct ArrayExcerpt {
    public static let rows = 16
    public static let columns = 8

    public let rows: [[String]]
    public let hasMoreRows, hasMoreColumns: Bool

    public init(_ array: NDArray) {
        let shape = array.shape
        var count = shape.map { _ in 1 }
        // One dimension is a list from top to bottom
        let rowAxis = max(0, shape.count - 2)
        count[rowAxis] = min(shape[rowAxis], Self.rows)
        if shape.count > 1 { count[shape.count - 1] = min(shape[shape.count - 1], Self.columns) }
        hasMoreRows = shape[rowAxis] > Self.rows
        hasMoreColumns = shape.count > 1 && shape[shape.count - 1] > Self.columns
        // Empty as well if one of the others has the size 0, so there is nothing to show
        let part = try? array.part(at: shape.map { _ in 0 }, shape: count)
        let elements = part.flatMap { $0.count == 0 ? nil : $0.elements(as: Value.self) } ?? []
        let columns = shape.count > 1 ? max(1, count[shape.count - 1]) : 1
        rows = stride(from: 0, to: elements.count, by: columns).map { row in elements[row..<min(row + columns, elements.count)].map(\.description) }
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
