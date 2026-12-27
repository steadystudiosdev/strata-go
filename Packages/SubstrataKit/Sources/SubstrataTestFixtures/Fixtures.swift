import Foundation

/// Golden wire-format fixtures written by the upstream Substrata C++ code.
/// Regenerate them with `Tools/GoldenFixtures/build.sh` (see its README).
public enum GoldenFixtures {
    public enum Missing: Error, CustomStringConvertible {
        case fixture(String)
        public var description: String {
            switch self {
            case .fixture(let name): "golden fixture \(name) is missing from the bundle"
            }
        }
    }

    /// The bytes of `Fixtures/<name>.bin`.
    public static func bytes(_ name: String) throws -> [UInt8] {
        guard let url = Bundle.module.url(forResource: name, withExtension: "bin", subdirectory: "Fixtures") else {
            throw Missing.fixture(name + ".bin")
        }
        return [UInt8](try Data(contentsOf: url))
    }

    /// Names of the `.basis` textures in `Fixtures/basis` (see `Tools/GoldenFixtures/build_basis.sh`).
    public static var textureNames: [String] {
        let urls = Bundle.module.urls(forResourcesWithExtension: "basis", subdirectory: "Fixtures/basis") ?? []
        return urls.map { $0.deletingPathExtension().lastPathComponent }.sorted()
    }

    /// The bytes of `Fixtures/basis/<name>.<ext>`: `basis` for the texture, `json` for what
    /// upstream decoded from it.
    public static func texture(_ name: String, extension ext: String = "basis") throws -> [UInt8] {
        guard let url = Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures/basis") else {
            throw Missing.fixture("basis/\(name).\(ext)")
        }
        return [UInt8](try Data(contentsOf: url))
    }

    /// Names of the `.bmesh` meshes in `Fixtures/bmesh` (see `Tools/GoldenFixtures/build_bmesh.sh`).
    public static var meshNames: [String] {
        let urls = Bundle.module.urls(forResourcesWithExtension: "bmesh", subdirectory: "Fixtures/bmesh") ?? []
        return urls.map { $0.deletingPathExtension().lastPathComponent }.sorted()
    }

    /// The bytes of `Fixtures/bmesh/<name>.<ext>`: `bmesh` for the mesh, `json` for what
    /// upstream decoded from it.
    public static func mesh(_ name: String, extension ext: String = "bmesh") throws -> [UInt8] {
        guard let url = Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures/bmesh") else {
            throw Missing.fixture("bmesh/\(name).\(ext)")
        }
        return [UInt8](try Data(contentsOf: url))
    }

    /// The bytes of `Fixtures/anim/<name>.<ext>`: `subanim` for a shared animation, `json` for
    /// what upstream AnimationData decoded (see `Tools/GoldenFixtures/build_bmesh.sh`).
    public static func animation(_ name: String, extension ext: String) throws -> [UInt8] {
        guard let url = Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures/anim") else {
            throw Missing.fixture("anim/\(name).\(ext)")
        }
        return [UInt8](try Data(contentsOf: url))
    }

    /// Names of the glTF and VRM files in `Fixtures/gltf` (see `Tools/GoldenFixtures/build_bmesh.sh`).
    public static var gltfNames: [String] {
        let urls = Bundle.module.urls(forResourcesWithExtension: "json", subdirectory: "Fixtures/gltf") ?? []
        return urls.map { $0.deletingPathExtension().lastPathComponent }.filter { !$0.hasSuffix(".anim") && !$0.hasSuffix(".placement") }.sorted()
    }

    /// The bytes of `Fixtures/gltf/<name>.<ext>`: `glb` for the file, and what upstream made
    /// of it: `bmesh` for the mesh, `anim.json` for its skeleton, `json` for its materials.
    public static func gltf(_ name: String, extension ext: String) throws -> [UInt8] {
        guard let url = Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures/gltf") else {
            throw Missing.fixture("gltf/\(name).\(ext)")
        }
        return [UInt8](try Data(contentsOf: url))
    }

    /// Names of the voxel groups in `Fixtures/voxels` (see `Tools/GoldenFixtures/build_voxels.sh`).
    public static var voxelNames: [String] {
        let urls = Bundle.module.urls(forResourcesWithExtension: "json", subdirectory: "Fixtures/voxels") ?? []
        return urls.map { $0.deletingPathExtension().lastPathComponent }.sorted()
    }

    /// The bytes of `Fixtures/voxels/<name>.<ext>`: `voxels` for the compressed group, `json`
    /// for what upstream made from it.
    public static func voxels(_ name: String, extension ext: String = "voxels") throws -> [UInt8] {
        guard let url = Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures/voxels") else {
            throw Missing.fixture("voxels/\(name).\(ext)")
        }
        return [UInt8](try Data(contentsOf: url))
    }

    /// Names of the voxel groups in `Fixtures/unwrap` (see `Tools/GoldenFixtures/build_unwrap.sh`).
    public static var unwrapNames: [String] {
        let urls = Bundle.module.urls(forResourcesWithExtension: "json", subdirectory: "Fixtures/unwrap") ?? []
        return urls.map { $0.deletingPathExtension().lastPathComponent }.sorted()
    }

    /// The bytes of `Fixtures/unwrap/<name>.<ext>`: `voxels` for the compressed group, `json`
    /// for the lightmap layouts upstream made from it.
    public static func unwrap(_ name: String, extension ext: String = "voxels") throws -> [UInt8] {
        guard let url = Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures/unwrap") else {
            throw Missing.fixture("unwrap/\(name).\(ext)")
        }
        return [UInt8](try Data(contentsOf: url))
    }

    /// Names of the KTX textures in `Fixtures/ktx` (see `Tools/GoldenFixtures/build_ktx.sh`).
    public static var ktxNames: [String] {
        let urls = Bundle.module.urls(forResourcesWithExtension: "json", subdirectory: "Fixtures/ktx") ?? []
        return urls.map { $0.deletingPathExtension().lastPathComponent }.sorted()
    }

    /// The bytes of `Fixtures/ktx/<name>.<ext>`: `ktx` or `ktx2` for the texture, `json` for
    /// what upstream decoded from it.
    public static func ktx(_ name: String, extension ext: String) throws -> [UInt8] {
        guard let url = Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures/ktx") else {
            throw Missing.fixture("ktx/\(name).\(ext)")
        }
        return [UInt8](try Data(contentsOf: url))
    }

    /// Names of the EXR images in `Fixtures/exr` (see `Tools/GoldenFixtures/make_exr.py`).
    public static var exrNames: [String] {
        let urls = Bundle.module.urls(forResourcesWithExtension: "json", subdirectory: "Fixtures/exr") ?? []
        return urls.map { $0.deletingPathExtension().lastPathComponent }.sorted()
    }

    /// The bytes of `Fixtures/exr/<name>.<ext>`: `exr` for the image, `json` for what OpenEXR
    /// decoded from it.
    public static func exr(_ name: String, extension ext: String = "exr") throws -> [UInt8] {
        guard let url = Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures/exr") else {
            throw Missing.fixture("exr/\(name).\(ext)")
        }
        return [UInt8](try Data(contentsOf: url))
    }

    /// The bytes of `Fixtures/images/<file>` (small jpg, png and gif test images).
    public static func image(_ file: String) throws -> [UInt8] {
        guard let url = Bundle.module.url(forResource: file, withExtension: nil, subdirectory: "Fixtures/images") else {
            throw Missing.fixture("images/\(file)")
        }
        return [UInt8](try Data(contentsOf: url))
    }
}
