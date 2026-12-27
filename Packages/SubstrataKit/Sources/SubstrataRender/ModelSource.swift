import Foundation
import SubstrataAssets
import SubstrataProtocol

/// Fetches and decodes the meshes objects show, off the main actor, sharing one decode
/// between every object that uses the same model.
public actor ModelSource {
    public enum Model: Sendable {
        case mesh(MeshData)
        /// The object has nothing this renderer draws yet (no model, or a kind of model that
        /// isn't decoded yet, such as glTF the server hasn't converted).
        case none
    }

    private let loader: ResourceLoader
    private var inFlight: [String: Task<Model, Error>] = [:]
    private var textures: [String: Task<GPUTexture?, Error>] = [:]

    public init(loader: ResourceLoader) {
        self.loader = loader
    }

    /// The mesh at `url`, downloaded through the cache and decoded once. When the server has
    /// no such file, each of `fallbacks` is tried in turn (other levels of detail); the result
    /// is kept under `url`.
    public func mesh(url: String, fallbacks: [String] = [], priority: Double = 0) async throws -> Model {
        if let task = inFlight[url] { return try await task.value }
        let loader = self.loader
        let task = Task<Model, Error> {
            guard ResourceKind(url: url) == .mesh else { return .none }
            let found = try await Self.firstFound(loader, [url] + fallbacks, priority: priority)
            guard ResourceKind(url: found.url) == .mesh else { return .none }
            let bytes = found.bytes
            return try await Task.detached(priority: .utility) {
                .mesh(try MeshData.posed(try BatchedMesh.decode(bytes)))
            }.value
        }
        inFlight[url] = task
        do {
            let model = try await task.value
            return model
        } catch {
            // Let a later request try again (the server may still be making it).
            inFlight[url] = nil
            throw error
        }
    }

    /// The first of `urls` the server has. Only "not found" moves on to the next; the last
    /// one's error is thrown.
    static func firstFound(_ loader: ResourceLoader, _ urls: [String], priority: Double = 0) async throws -> (url: String, bytes: [UInt8]) {
        for (i, url) in urls.enumerated() {
            do {
                return (url, try await loader.data(for: url, priority: priority))
            } catch ResourceLoader.LoadError.notFound(_) where i < urls.count - 1 {
                continue
            }
        }
        throw ResourceLoader.LoadError.notFound(urls.last ?? "")
    }

    /// Forgets decoded meshes nobody asked for again, to free memory. Callers keep their own
    /// GPU copies.
    public func forget(url: String) {
        inFlight[url] = nil
    }

    /// The texture at `url`, transcoded to ASTC 4x4, or nil for kinds not decoded for drawing
    /// yet (only `.basis` is, which is what servers send clients that ask for it). Missing
    /// files fall back to `fallbacks` in turn, as for meshes.
    public func texture(url: String, fallbacks: [String] = [], priority: Double = 0) async throws -> GPUTexture? {
        if let task = textures[url] { return try await task.value }
        let loader = self.loader
        let task = Task<GPUTexture?, Error> {
            let candidates = ([url] + fallbacks).filter { ResourceKind(url: $0) == .basisTexture }
            guard !candidates.isEmpty else { return nil }
            let bytes = try await Self.firstFound(loader, candidates, priority: priority).bytes
            let maxSide = Self.maxObjectTextureSide
            return try await Task.detached(priority: .utility) {
                let texture = try BasisTexture.decode(bytes, target: .astc)
                return maxSide > 0 ? texture.limited(toSide: maxSide) : texture
            }.value
        }
        textures[url] = task
        do {
            return try await task.value
        } catch {
            textures[url] = nil
            throw error
        }
    }

    /// Experiment, off by default: object pictures wider or taller than this keep only their
    /// smaller mip levels on the GPU (`-SubstrataObjectTextureSide 2048`). The file is still
    /// downloaded and transcoded in full, so this saves memory only. Upstream's web client
    /// caps pictures at 1024 on phones (Dec 9 2026). 0 (the default) keeps them whole.
    public nonisolated static let maxObjectTextureSide: Int = max(0, UserDefaults.standard.integer(forKey: "SubstrataObjectTextureSide"))

    /// Drops a decoded texture once it is on the GPU, or no longer wanted.
    public func forgetTexture(url: String) {
        textures[url] = nil
    }

    /// The lightmap at `url`, ready for the GPU: EXR as half float, KTX as it is (BC6H). Nil for
    /// kinds not drawn, such as KTX on a GPU without BC (`bc` false), as upstream skips them.
    /// Each lightmap belongs to one object, so nothing is shared or kept.
    public nonisolated func lightmap(url: String, bc: Bool) async throws -> GPUTexture? {
        let kind = ResourceKind(url: url)
        guard kind == .imageTexture || (kind == .ktxTexture && bc) else { return nil }
        let bytes = try await loader.data(for: url)
        return try await Task.detached(priority: .utility) { () -> GPUTexture? in
            if EXRImage.isEXR(bytes) { return try EXRImage.decode(bytes).gpuTexture() }
            if kind == .ktxTexture {
                let texture = try KTXTexture.decode(bytes)
                return texture.format == .bc6hRGBUFloat ? texture : nil
            }
            return nil
        }.value
    }

    /// Where a voxel object sits, which its lightmap layout depends on.
    public struct Placement: Sendable {
        public var position: SIMD3<Double>
        public var axis: SIMD3<Float>
        public var angle: Float
        public var scale: SIMD3<Float>

        public init(position: SIMD3<Double>, axis: SIMD3<Float>, angle: Float, scale: SIMD3<Float>) {
            self.position = position
            self.axis = axis
            self.angle = angle
            self.scale = scale
        }
    }

    /// Meshes a voxel group at the subsampling upstream uses for the level of detail. With a
    /// placement, it also lays out lightmap coordinates the way upstream (and the lightmapper)
    /// does for an object with a lightmap.
    public nonisolated func voxels(_ compressed: [UInt8], lodLevel: Int, transparentMaterials: [Bool],
                                   lightmapPlacement: Placement? = nil) async throws -> Model {
        try await Task.detached(priority: .utility) {
            let voxels = try VoxelGroup.decompress(compressed)
            guard !voxels.isEmpty else { return Model.none }
            let subsample = VoxelMesh.subsample(forLODLevel: lodLevel, voxelCount: voxels.count)
            let mesh = try VoxelMesh.build(voxels, subsample: subsample, transparentMaterials: transparentMaterials)
            let uvs = lightmapPlacement.map { p in
                LightmapUnwrap.voxelLightmapUVs(mesh, position: p.position, axis: p.axis, angle: p.angle, scale: p.scale)
            }
            return .mesh(MeshData(mesh, lightmapUVs: uvs))
        }.value
    }
}
