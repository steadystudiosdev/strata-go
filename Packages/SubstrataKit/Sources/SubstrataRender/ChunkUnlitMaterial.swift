#if canImport(RealityKit)
import Foundation
import RealityKit

/// The cheap material for far-away chunk models: a shader graph (`Materials/ChunkUnlit.usda`)
/// that shows the vertex colour unlit. `ChunkMesh.bakeLight` mixes the light into the colours.
@MainActor
public enum ChunkUnlitMaterial {
    public enum LoadError: Error, CustomStringConvertible {
        case missingFile

        public var description: String { "chunk material: ChunkUnlit.usda is missing from the bundle" }
    }

    public static let file = "ChunkUnlit.usda"
    public static let materialPath = "/Root/ChunkUnlit"

    public static func load() async throws -> ShaderGraphMaterial {
        guard Bundle.module.url(forResource: "ChunkUnlit", withExtension: "usda") != nil else { throw LoadError.missingFile }
        return try await ShaderGraphMaterial(named: materialPath, from: file, in: Bundle.module)
    }
}
#endif
