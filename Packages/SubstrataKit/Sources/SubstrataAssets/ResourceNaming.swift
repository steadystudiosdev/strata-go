/// How the desktop client names a file it uploads: the name with every character that isn't
/// an ASCII letter or digit made `_`, then `_`, the file's hash and its extension (upstream
/// `ResourceManager::URLForNameAndExtensionAndHash`). The hash is xxHash64 with seed 1 over
/// the file's bytes (glare-core `FileChecksum::fileChecksum`), so the same file always gets the
/// same URL and the server only asks for it once.
public enum ResourceNaming {
    public static func url(name: String, extension ext: String, bytes: [UInt8]) -> String {
        url(name: name, extension: ext, hash: xxHash64(bytes, seed: 1))
    }

    public static func url(name: String, extension ext: String, hash: UInt64) -> String {
        sanitised(name) + "_" + String(hash) + "." + ext
    }

    /// Byte by byte, as upstream: a character outside ASCII becomes one `_` per UTF-8 byte.
    static func sanitised(_ name: String) -> String {
        String(decoding: name.utf8.map { b in
            (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) ? b : 0x5F
        }, as: UTF8.self)
    }

    // MARK: xxHash64

    private static let p1: UInt64 = 0x9E37_79B1_85EB_CA87
    private static let p2: UInt64 = 0xC2B2_AE3D_27D4_EB4F
    private static let p3: UInt64 = 0x1656_67B1_9E37_79F9
    private static let p4: UInt64 = 0x85EB_CA77_C2B2_AE63
    private static let p5: UInt64 = 0x27D4_EB2F_1656_67C5

    private static func rotl(_ x: UInt64, _ r: UInt64) -> UInt64 { (x << r) | (x >> (64 - r)) }

    private static func round(_ acc: UInt64, _ input: UInt64) -> UInt64 {
        rotl(acc &+ input &* p2, 31) &* p1
    }

    private static func merge(_ acc: UInt64, _ val: UInt64) -> UInt64 {
        (acc ^ round(0, val)) &* p1 &+ p4
    }

    /// xxHash64 (XXH64), as the reference implementation.
    public static func xxHash64(_ bytes: [UInt8], seed: UInt64) -> UInt64 {
        bytes.withUnsafeBytes { buf -> UInt64 in
            let n = buf.count
            func u64(_ i: Int) -> UInt64 { UInt64(littleEndian: buf.loadUnaligned(fromByteOffset: i, as: UInt64.self)) }
            func u32(_ i: Int) -> UInt64 { UInt64(UInt32(littleEndian: buf.loadUnaligned(fromByteOffset: i, as: UInt32.self))) }

            var i = 0
            var h: UInt64
            if n >= 32 {
                var v1 = seed &+ p1 &+ p2, v2 = seed &+ p2, v3 = seed, v4 = seed &- p1
                while i + 32 <= n {
                    v1 = round(v1, u64(i)); v2 = round(v2, u64(i + 8))
                    v3 = round(v3, u64(i + 16)); v4 = round(v4, u64(i + 24))
                    i += 32
                }
                h = rotl(v1, 1) &+ rotl(v2, 7) &+ rotl(v3, 12) &+ rotl(v4, 18)
                h = merge(h, v1); h = merge(h, v2); h = merge(h, v3); h = merge(h, v4)
            } else {
                h = seed &+ p5
            }
            h = h &+ UInt64(n)

            while i + 8 <= n {
                h ^= round(0, u64(i))
                h = rotl(h, 27) &* p1 &+ p4
                i += 8
            }
            if i + 4 <= n {
                h ^= u32(i) &* p1
                h = rotl(h, 23) &* p2 &+ p3
                i += 4
            }
            while i < n {
                h ^= UInt64(buf[i]) &* p5
                h = rotl(h, 11) &* p1
                i += 1
            }
            h ^= h >> 33
            h = h &* p2
            h ^= h >> 29
            h = h &* p3
            h ^= h >> 32
            return h
        }
    }
}
