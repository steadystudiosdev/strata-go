import CZstd

/// Zstandard decompression, for the compressed parcel and object sends.
public enum Zstd {
    public enum Error: Swift.Error, Equatable, CustomStringConvertible {
        case failed(String)
        /// More output than the caller allows.
        case tooLarge(limit: Int)
        /// The data stopped in the middle of a frame.
        case truncated

        public var description: String {
            switch self {
            case .failed(let why): "zstd: \(why)"
            case .tooLarge(let limit): "zstd: more than \(limit) bytes of output"
            case .truncated: "zstd: data ends in the middle of a frame"
            }
        }
    }

    /// Decompresses one or more zstd frames. Throws rather than produce more than `maxOutput` bytes.
    public static func decompress(_ input: [UInt8], maxOutput: Int) throws -> [UInt8] {
        guard let ctx = ZSTD_createDCtx() else { throw Error.failed("out of memory") }
        defer { ZSTD_freeDCtx(ctx) }

        var output: [UInt8] = []
        var chunk = [UInt8](repeating: 0, count: ZSTD_DStreamOutSize())
        var frameRemaining = 1 // ZSTD_decompressStream returns 0 once a frame is complete.

        try input.withUnsafeBytes { src in
            var inBuf = ZSTD_inBuffer(src: src.baseAddress, size: src.count, pos: 0)
            while true {
                let produced = try chunk.withUnsafeMutableBytes { dst -> Int in
                    var outBuf = ZSTD_outBuffer(dst: dst.baseAddress, size: dst.count, pos: 0)
                    let result = ZSTD_decompressStream(ctx, &outBuf, &inBuf)
                    if ZSTD_isError(result) != 0 {
                        throw Error.failed(String(cString: ZSTD_getErrorName(result)))
                    }
                    frameRemaining = result
                    return outBuf.pos
                }
                guard output.count + produced <= maxOutput else { throw Error.tooLarge(limit: maxOutput) }
                output.append(contentsOf: chunk[0..<produced])

                let inputDone = inBuf.pos >= inBuf.size
                // A full output chunk may mean more is waiting to be flushed.
                if inputDone && produced < chunk.count { break }
                if inputDone && produced == 0 { break }
            }
        }
        guard frameRemaining == 0 else { throw Error.truncated }
        return output
    }
}
