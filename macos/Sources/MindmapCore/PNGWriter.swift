import CZlib
import Foundation

/// Writes a PNG row by row, so that a picture never has to be in memory as a whole. ImageIO cannot do that.
/// 8 bits per channel, sRGB, without transparency.
public final class PNGWriter {
    public enum Problem: Error {
        /// The picture has other rows than announced.
        case wrongNumberOfRows
        case compression(Int32)
    }

    private let width: Int
    private let height: Int
    private let output: (UnsafeRawBufferPointer) throws -> Void
    private var stream = UnsafeMutablePointer<z_stream>.allocate(capacity: 1)
    private var rowsWritten = 0
    /// Rows without the unused fourth byte of a pixel
    private var row: [UInt8]
    private var previous: [UInt8]
    /// Each with the number of its filter in front
    private var left: [UInt8]
    private var above: [UInt8]
    private var compressed = [UInt8](repeating: 0, count: 256 * 1024)

    /// `output` gets the file piece by piece. If it throws, the file is of no use.
    public init(width: Int, height: Int, pixelsPerPoint: Double, output: @escaping (UnsafeRawBufferPointer) throws -> Void) throws {
        precondition(width > 0 && height > 0 && width <= Int32.max / 4 && height <= Int32.max)
        self.width = width
        self.height = height
        self.output = output
        row = [UInt8](repeating: 0, count: width * 3)
        previous = row
        left = [UInt8](repeating: 1, count: width * 3 + 1)
        above = [UInt8](repeating: 2, count: width * 3 + 1)
        stream.initialize(to: z_stream())
        let result = deflateInit2_(
            stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, 15, 9, Z_DEFAULT_STRATEGY, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)
        )
        guard result == Z_OK else { throw Problem.compression(result) }

        try write([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        // 8 bits, RGB, the only compression, the only set of filters, not interlaced
        try writeChunk("IHDR", bytes(width) + bytes(height) + [8, 2, 0, 0, 0])
        try writeChunk("sRGB", [0])
        // For programs that do not know sRGB
        try writeChunk("gAMA", bytes(45455))
        // Other programs show the picture as large as the map
        let perMeter = bytes(Int((72 * pixelsPerPoint / 0.0254).rounded()))
        try writeChunk("pHYs", perMeter + perMeter + [1])
    }

    deinit {
        deflateEnd(stream)
        stream.deinitialize(count: 1)
        stream.deallocate()
    }

    /// The next rows from the top, four bytes per pixel: red, green, blue and one that is ignored.
    public func append(_ pixels: UnsafeRawPointer, bytesPerRow: Int, rows: Int) throws {
        guard rows >= 0, rowsWritten + rows <= height else { throw Problem.wrongNumberOfRows }
        for index in 0..<rows {
            swap(&row, &previous)
            try compress(filtered(pixels + index * bytesPerRow), flush: Z_NO_FLUSH)
        }
        rowsWritten += rows
    }

    public func finish() throws {
        guard rowsWritten == height else { throw Problem.wrongNumberOfRows }
        try compress([], flush: Z_FINISH)
        try writeChunk("IEND", [])
    }

    /// Rows compress better as differences to the pixel on the left or above, whichever are smaller.
    private func filtered(_ pixels: UnsafeRawPointer) -> [UInt8] {
        let count = width * 3
        var leftSum = 0, aboveSum = 0
        row.withUnsafeMutableBufferPointer { row in
            let source = pixels.assumingMemoryBound(to: UInt8.self)
            for x in 0..<width {
                row[x * 3] = source[x * 4]
                row[x * 3 + 1] = source[x * 4 + 1]
                row[x * 3 + 2] = source[x * 4 + 2]
            }
        }
        row.withUnsafeBufferPointer { row in
            previous.withUnsafeBufferPointer { previous in
                above.withUnsafeMutableBufferPointer { above in
                    for x in 0..<count {
                        let difference = row[x] &- previous[x]
                        above[x + 1] = difference
                        aboveSum &+= Int(min(difference, 0 &- difference))
                    }
                }
            }
            guard aboveSum > 0 else { return }
            left.withUnsafeMutableBufferPointer { left in
                for x in 0..<min(3, count) { left[x + 1] = row[x] }
                for x in 3..<max(3, count) {
                    let difference = row[x] &- row[x - 3]
                    left[x + 1] = difference
                    leftSum &+= Int(min(difference, 0 &- difference))
                }
            }
        }
        return aboveSum <= leftSum ? above : left
    }

    private func compress(_ data: [UInt8], flush: Int32) throws {
        try data.withUnsafeBufferPointer { data in
            stream.pointee.next_in = UnsafeMutablePointer(mutating: data.baseAddress)
            stream.pointee.avail_in = UInt32(data.count)
            while true {
                let capacity = compressed.count
                let used = Int(stream.pointee.total_out) % capacity
                let result = compressed.withUnsafeMutableBufferPointer { buffer -> Int32 in
                    stream.pointee.next_out = buffer.baseAddress! + used
                    stream.pointee.avail_out = UInt32(capacity - used)
                    return deflate(stream, flush)
                }
                guard result == Z_OK || result == Z_STREAM_END || result == Z_BUF_ERROR else { throw Problem.compression(result) }
                let isFull = stream.pointee.avail_out == 0
                if isFull { try writeChunk("IDAT", compressed) }
                if result == Z_STREAM_END {
                    if !isFull { try writeChunk("IDAT", Array(compressed[0..<Int(stream.pointee.total_out) % capacity])) }
                    return
                }
                if !isFull && flush == Z_NO_FLUSH { return }
            }
        }
    }

    private func writeChunk(_ name: String, _ data: [UInt8]) throws {
        let named = Array(name.utf8) + data
        try write(bytes(data.count) + named + bytes(Int(crc32(0, named, UInt32(named.count)))))
    }

    private func write(_ data: [UInt8]) throws {
        try data.withUnsafeBytes(output)
    }

    private func bytes(_ number: Int) -> [UInt8] {
        withUnsafeBytes(of: UInt32(truncatingIfNeeded: number).bigEndian, Array.init)
    }
}
