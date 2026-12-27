import Foundation
import Testing
import simd
@testable import SubstrataAssets

/// Prints what is in a `.bmesh` file, for chasing a model that draws wrong on device. Runs only
/// when `SUBSTRATA_INSPECT_MESH` names one or more files (separated by commas):
///
///     SUBSTRATA_INSPECT_MESH=/tmp/a.bmesh,/tmp/b.bmesh swift test --filter MeshFileInspection
@Suite("Mesh file inspection")
struct MeshFileInspection {
    static let paths = (ProcessInfo.processInfo.environment["SUBSTRATA_INSPECT_MESH"] ?? "")
        .split(separator: ",").map(String.init)

    @Test(.enabled(if: !paths.isEmpty)) func inspect() throws {
        for path in Self.paths {
            let bytes = [UInt8](try Data(contentsOf: URL(fileURLWithPath: path)))
            let mesh = try BatchedMesh.decode(bytes)
            func f(_ v: SIMD3<Float>) -> String { String(format: "%.4f, %.4f, %.4f", v.x, v.y, v.z) }
            print("== \(path) (\(bytes.count) B)")
            print("attributes: " + mesh.attributes.map { "\($0.type) \($0.componentType) @\($0.offset)" }.joined(separator: "; "))
            print("vertices \(mesh.vertexCount), indices \(mesh.indexCount) (\(mesh.indexType)), file aabb \(f(mesh.aabbMin)) .. \(f(mesh.aabbMax))")
            let positions = mesh.positions()
            var lo = SIMD3<Float>(repeating: .infinity), hi = SIMD3<Float>(repeating: -.infinity)
            for p in positions { lo = simd_min(lo, p); hi = simd_max(hi, p) }
            print("decoded vertex bounds \(f(lo)) .. \(f(hi))")
            let indices = mesh.indices()
            for (i, b) in mesh.batches.enumerated() {
                var blo = SIMD3<Float>(repeating: .infinity), bhi = SIMD3<Float>(repeating: -.infinity)
                var longest: Float = 0
                let range = Int(b.indicesStart) ..< Int(b.indicesStart + b.numIndices)
                for t in stride(from: range.lowerBound, to: range.upperBound - 2, by: 3) {
                    let a = positions[Int(indices[t])], c = positions[Int(indices[t + 1])], d = positions[Int(indices[t + 2])]
                    for p in [a, c, d] { blo = simd_min(blo, p); bhi = simd_max(bhi, p) }
                    longest = max(longest, simd_length(a - c), simd_length(c - d), simd_length(d - a))
                }
                print("batch \(i): material \(b.materialIndex), \(b.numIndices / 3) triangles, bounds \(f(blo)) .. \(f(bhi)), longest edge \(longest)")
            }
            // The spread of the vertices: a few far-off ones would stretch the bounds.
            let centre = positions.reduce(SIMD3<Float>.zero, +) / Float(max(positions.count, 1))
            let distances = positions.map { simd_length($0 - centre) }.sorted()
            if !distances.isEmpty {
                let q = { (x: Double) in distances[min(distances.count - 1, Int(Double(distances.count) * x))] }
                print("distance from mean \(f(centre)): p50 \(q(0.5)), p90 \(q(0.9)), p99 \(q(0.99)), max \(distances.last!)")
            }
            print("first vertices: " + positions.prefix(8).map(f).joined(separator: " | "))
        }
    }
}
