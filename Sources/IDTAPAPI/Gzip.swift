// gunzip for spec_data.gz.
//
// The spectrogram is a rows × cols uint8 matrix the server stores gzipped. The canvas
// wants raw bytes it can hand to Metal, and the file is tens of megabytes, so we
// decompress once at download time into spec_data.u8 rather than on every open.
//
// zlib rather than the Compression framework: COMPRESSION_ZLIB is raw deflate and would
// need the gzip header/trailer stripped by hand, and zlib is right there in the SDK.

import Foundation
import zlib

public enum GzipError: Error, Equatable {
    case corrupt(Int32)
    case truncated
}

public enum Gzip {
    /// Inflate a gzip (or zlib) stream. `windowBits = 47` = 15 + 32: 32 turns on automatic
    /// header detection, so both wrappings work.
    public static func inflate(_ input: Data) throws -> Data {
        if input.isEmpty { return Data() }
        var stream = z_stream()
        var status = inflateInit2_(&stream, 47, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard status == Z_OK else { throw GzipError.corrupt(status) }
        defer { inflateEnd(&stream) }

        var output = Data()
        let chunkSize = 1 << 18
        var chunk = [UInt8](repeating: 0, count: chunkSize)

        try input.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            stream.next_in = UnsafeMutablePointer(mutating: raw.bindMemory(to: Bytef.self).baseAddress!)
            stream.avail_in = uInt(input.count)
            repeat {
                try chunk.withUnsafeMutableBufferPointer { buf in
                    stream.next_out = buf.baseAddress!
                    stream.avail_out = uInt(chunkSize)
                    status = zlib.inflate(&stream, Z_NO_FLUSH)
                    guard status == Z_OK || status == Z_STREAM_END || status == Z_BUF_ERROR else {
                        throw GzipError.corrupt(status)
                    }
                    output.append(buf.baseAddress!, count: chunkSize - Int(stream.avail_out))
                }
            } while status != Z_STREAM_END && stream.avail_in > 0
        }
        guard status == Z_STREAM_END else { throw GzipError.truncated }
        return output
    }

    /// Deflate with a gzip wrapper. Only the tests need this (to build fixtures), but it
    /// keeps the round trip honest in one place.
    public static func deflate(_ input: Data, level: Int32 = Z_DEFAULT_COMPRESSION) throws -> Data {
        var stream = z_stream()
        var status = deflateInit2_(&stream, level, Z_DEFLATED, 31, 8, Z_DEFAULT_STRATEGY,
                                   ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard status == Z_OK else { throw GzipError.corrupt(status) }
        defer { deflateEnd(&stream) }

        var output = Data()
        let chunkSize = 1 << 16
        var chunk = [UInt8](repeating: 0, count: chunkSize)
        var source = input
        if source.isEmpty { source = Data() }

        source.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            if let base = raw.bindMemory(to: Bytef.self).baseAddress {
                stream.next_in = UnsafeMutablePointer(mutating: base)
            }
            stream.avail_in = uInt(source.count)
            repeat {
                chunk.withUnsafeMutableBufferPointer { buf in
                    stream.next_out = buf.baseAddress!
                    stream.avail_out = uInt(chunkSize)
                    status = zlib.deflate(&stream, Z_FINISH)
                    output.append(buf.baseAddress!, count: chunkSize - Int(stream.avail_out))
                }
            } while status == Z_OK
        }
        guard status == Z_STREAM_END else { throw GzipError.corrupt(status) }
        return output
    }
}
