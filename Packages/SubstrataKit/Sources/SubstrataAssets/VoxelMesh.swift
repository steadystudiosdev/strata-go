import SubstrataProtocol

/// One voxel of a voxel group: a unit cube at an integer position, with a material index.
public struct Voxel: Hashable, Sendable {
    public var position: SIMD3<Int32>
    public var material: Int32

    public init(_ position: SIMD3<Int32>, material: Int32) {
        self.position = position
        self.material = material
    }
}

/// Voxel groups as servers send them in a world object's `compressedVoxels`
/// (upstream `WorldObject::compressVoxelGroup` and `decompressVoxelGroup`).
///
/// Decompressed, the data is int32s: the material count, then for each material a voxel
/// count and that many positions, each stored as the offset from the voxel before.
public enum VoxelGroup {
    public enum DecodeError: Error, Equatable, CustomStringConvertible {
        case invalid(String)

        public var description: String {
            switch self {
            case .invalid(let why): "voxels: \(why)"
            }
        }
    }

    /// Upstream's limit is 64 million voxels. A phone can't hold that many, so the default
    /// is lower; the largest seen in the main world is about 8.3 million.
    public static let defaultMaxVoxels = 10_000_000

    /// The voxels, grouped by material in material order, as upstream returns them.
    public static func decompress(_ compressed: [UInt8], maxVoxels: Int = defaultMaxVoxels) throws -> [Voxel] {
        let bytes: [UInt8]
        do {
            bytes = try Zstd.decompress(compressed, maxOutput: maxVoxels * 12 + (1 << 20))
        } catch {
            throw DecodeError.invalid("decompression failed: \(error)")
        }
        guard bytes.count % 4 == 0 else { throw DecodeError.invalid("data is not whole int32s") }

        return try bytes.withUnsafeBytes { raw -> [Voxel] in
            let count = bytes.count / 4
            func int(_ i: Int) throws -> Int32 {
                guard i < count else { throw DecodeError.invalid("data ends early") }
                return Int32(littleEndian: raw.loadUnaligned(fromByteOffset: i * 4, as: Int32.self))
            }

            // First pass: check the counts, as upstream does before allocating.
            let materials = Int(try int(0))
            guard materials >= 0 else { throw DecodeError.invalid("negative material count") }
            var total = 0
            var i = 1
            for _ in 0..<materials {
                let n = Int(try int(i))
                guard n >= 0, n <= 64_000_000 else { throw DecodeError.invalid("voxel count is too large: \(n)") }
                total += n
                guard total <= maxVoxels else { throw DecodeError.invalid("more than \(maxVoxels) voxels") }
                i += 1 + 3 * n
                guard i <= count else { throw DecodeError.invalid("data ends early") }
            }
            guard i == count else { throw DecodeError.invalid("didn't reach EOF while reading voxels") }

            var voxels: [Voxel] = []
            voxels.reserveCapacity(total)
            var position = SIMD3<Int32>.zero
            i = 1
            for m in 0..<materials {
                let n = Int(try int(i))
                i += 1
                for _ in 0..<n {
                    // Upstream adds with int wrap-around.
                    let dx = try int(i), dy = try int(i + 1), dz = try int(i + 2)
                    position &+= SIMD3(dx, dy, dz)
                    i += 3
                    voxels.append(Voxel(position, material: Int32(m)))
                }
            }
            return voxels
        }
    }
}

/// A triangle mesh for a voxel group, with each run of same-material faces merged into the
/// largest rectangles it can make ("greedy meshing"). Port of upstream
/// `VoxelMeshBuilding::makeIndigoMeshForVoxelGroup` (shared/VoxelMeshBuilding.cpp): the
/// vertices and triangles come out in the same order as upstream's.
public struct VoxelMesh: Sendable, Equatable {
    public struct Triangle: Sendable, Equatable {
        public var indices: (UInt32, UInt32, UInt32)
        public var material: UInt32

        public static func == (a: Triangle, b: Triangle) -> Bool {
            a.indices == b.indices && a.material == b.material
        }
    }

    public enum BuildError: Error, Equatable, CustomStringConvertible {
        case invalid(String)

        public var description: String {
            switch self {
            case .invalid(let why): "voxel mesh: \(why)"
            }
        }
    }

    /// In voxel units: voxel (x, y, z) fills the cube from (x, y, z) to (x+1, y+1, z+1), or the
    /// subsampled equivalent.
    public var positions: [SIMD3<Float>]
    public var triangles: [Triangle]
    public var boundsMin: SIMD3<Float>
    public var boundsMax: SIMD3<Float>

    /// One more than the highest material index used.
    public var materialCount: Int {
        Int(triangles.lazy.map(\.material).max() ?? 0) + 1
    }

    /// Upstream's limit on the voxel array: 64 MB of uint8, about 64 million cells.
    static let maxCells = 1 << 26

    /// - Parameters:
    ///   - subsample: 1, 2 or 4 (a power of two). Upstream uses 2 for LOD level 1 and 4 for
    ///     level 2: each cell takes the material of the last voxel that falls in it.
    ///   - transparentMaterials: indices of materials that are see-through, so faces between
    ///     them and other materials are kept. Missing entries are opaque.
    public static func build(_ voxels: [Voxel], subsample: Int = 1, transparentMaterials: [Bool] = []) throws -> VoxelMesh {
        guard !voxels.isEmpty else { throw BuildError.invalid("No voxels") }
        guard subsample >= 1, subsample & (subsample - 1) == 0 else { throw BuildError.invalid("subsample must be a power of two") }
        let shift = Int32(subsample.trailingZeroBitCount)

        var lo = SIMD3<Int32>(repeating: .max), hi = SIMD3<Int32>(repeating: .min)
        var maxMaterial: Int32 = 0
        for v in voxels {
            let p = v.position &>> shift
            lo = pointwiseMin(lo, p)
            hi = pointwiseMax(hi, p)
            guard v.material >= 0 else { throw BuildError.invalid("Invalid mat index (< 0)") }
            maxMaterial = max(maxMaterial, v.material)
        }
        guard maxMaterial < 255 else { throw BuildError.invalid("Too many materials") }
        guard lo.x >= -32768, lo.y >= -32768, lo.z >= -32768,
              hi.x <= 32766, hi.y <= 32766, hi.z <= 32766 else {
            throw BuildError.invalid("Invalid voxel position coord")
        }
        let res = SIMD3<Int>(truncatingIfNeeded: hi &- lo) &+ 1
        guard res.x <= 100_000, res.y <= 100_000, res.z <= 100_000 else {
            throw BuildError.invalid("Voxel dimension span exceeds 100000")
        }
        guard res.x * res.y * res.z <= maxCells else { throw BuildError.invalid("Voxel array is too large") }

        let empty = UInt8.max
        var cells = [UInt8](repeating: empty, count: res.x * res.y * res.z)
        func cellIndex(_ c: SIMD3<Int>) -> Int { c.x + res.x * (c.y + res.y * c.z) }
        for v in voxels {
            let c = SIMD3<Int>(truncatingIfNeeded: (v.position &>> shift) &- lo)
            cells[cellIndex(c)] = UInt8(v.material)
        }

        var transparent = [Bool](repeating: false, count: 256)
        for (i, t) in transparentMaterials.prefix(256).enumerated() { transparent[i] = t }

        var mesh = VoxelMesh(positions: [], triangles: [], boundsMin: .zero, boundsMax: .zero)
        // Grid corner (relative to `lo`) to vertex index. Upstream packs the corner into a
        // small key; the corner itself is equivalent and gives the same vertex order.
        var vertexIndex: [SIMD3<Int32>: UInt32] = [:]
        let origin = SIMD3<Float>(lo)

        func vertex(_ corner: SIMD3<Int32>) -> UInt32 {
            if let i = vertexIndex[corner] { return i }
            let i = UInt32(mesh.positions.count)
            vertexIndex[corner] = i
            mesh.positions.append(SIMD3<Float>(corner) + origin)
            return i
        }

        cells.withUnsafeBufferPointer { cells in
            for dim in 0..<3 {
                // a x b = dim.
                let (da, db) = dim == 0 ? (1, 2) : (dim == 1 ? (2, 0) : (0, 1))
                let aSize = res[da], bSize = res[db], dimSize = res[dim]
                var needed = [UInt8](repeating: empty, count: aSize * bSize)

                for d in 0..<dimSize {
                    for upper in [false, true] {
                        // Which faces of this slice are needed, and with which material.
                        var c = SIMD3<Int>.zero
                        c[dim] = d
                        let adjacentD = upper ? d + 1 : d - 1
                        let adjacentInside = upper ? d < dimSize - 1 : d > 0
                        for y in 0..<bSize {
                            for x in 0..<aSize {
                                c[da] = x
                                c[db] = y
                                var face = empty
                                let mat = cells[cellIndex(c)]
                                if mat != empty {
                                    if adjacentInside {
                                        var n = c
                                        n[dim] = adjacentD
                                        let other = cells[cellIndex(n)]
                                        if other == empty || (transparent[Int(other)] && other != mat) {
                                            face = mat
                                        }
                                    } else {
                                        face = mat
                                    }
                                }
                                needed[x + y * aSize] = face
                            }
                        }

                        // Grow a rectangle from each needed face, alternately in x and y.
                        for startY in 0..<bSize {
                            for startX in 0..<aSize {
                                let mat = needed[startX + startY * aSize]
                                guard mat != empty else { continue }
                                var endX = startX + 1, endY = startY + 1
                                var growX = true, growY = true
                                while growX || growY {
                                    if growX {
                                        if endX < aSize {
                                            for y in startY..<endY where needed[endX + y * aSize] != mat {
                                                growX = false
                                                break
                                            }
                                            if growX { endX += 1 }
                                        } else {
                                            growX = false
                                        }
                                    }
                                    if growY {
                                        if endY < bSize {
                                            for x in startX..<endX where needed[x + endY * aSize] != mat {
                                                growY = false
                                                break
                                            }
                                            if growY { endY += 1 }
                                        } else {
                                            growY = false
                                        }
                                    }
                                }
                                for y in startY..<endY {
                                    for x in startX..<endX { needed[x + y * aSize] = empty }
                                }

                                func corner(_ a: Int, _ b: Int) -> SIMD3<Int32> {
                                    var p = SIMD3<Int32>.zero
                                    p[dim] = Int32(upper ? d + 1 : d)
                                    p[da] = Int32(a)
                                    p[db] = Int32(b)
                                    return p
                                }
                                let v0 = vertex(corner(startX, startY))
                                let v1, v2, v3: UInt32
                                if upper {
                                    v1 = vertex(corner(endX, startY))
                                    v2 = vertex(corner(endX, endY))
                                    v3 = vertex(corner(startX, endY))
                                } else {
                                    v1 = vertex(corner(startX, endY))
                                    v2 = vertex(corner(endX, endY))
                                    v3 = vertex(corner(endX, startY))
                                }
                                let m = UInt32(mat)
                                mesh.triangles.append(Triangle(indices: (v0, v1, v2), material: m))
                                mesh.triangles.append(Triangle(indices: (v0, v2, v3), material: m))
                            }
                        }
                    }
                }
            }
        }

        // Upstream Mesh::endOfModel: bounds of the vertices.
        var bmin = SIMD3<Float>(repeating: .infinity), bmax = SIMD3<Float>(repeating: -.infinity)
        for p in mesh.positions {
            bmin = pointwiseMin(bmin, p)
            bmax = pointwiseMax(bmax, p)
        }
        mesh.boundsMin = bmin
        mesh.boundsMax = bmax
        return mesh
    }

    /// Upstream LoadModelTask: groups of more than 256 voxels have LOD levels, built by
    /// subsampling by 2 at level 1 and 4 at level 2.
    public static func subsample(forLODLevel level: Int, voxelCount: Int) -> Int {
        let maxLevel = voxelCount > 256 ? 2 : 0
        switch min(level, maxLevel) {
        case 1: return 2
        case 2: return 4
        default: return 1
        }
    }
}
