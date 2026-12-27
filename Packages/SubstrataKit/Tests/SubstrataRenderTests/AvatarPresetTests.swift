import Foundation
import simd
import Testing
import SubstrataProtocol
@testable import SubstrataRender

@Suite("Avatar presets")
struct AvatarPresetTests {
    @Test func classicIsWornAsUpstreamsDefault() {
        #expect(AvatarPreset.classic.settings == AvatarSettings())
        #expect(AvatarPreset.matching(AvatarSettings()) == .classic)
        // Its colours are upstream's Avatar::defaultMat0Col and defaultMat1Col.
        #expect(AvatarPreset.classic.materials == AvatarModel.defaultMaterials)
    }

    @Test func colouredRobotsNameTheServersXbot() {
        for preset in AvatarPreset.all where preset != .classic {
            let s = preset.settings
            #expect(s.modelURL == AvatarModel.uploadedDefaultModelURL)
            #expect(AvatarModel.defaultModelFiles(for: s)[s.modelURL] == (try? AvatarModel.defaultMeshBytes()))
            #expect(s.materials.count == 2)
            #expect(s.preObjectToWorldMatrix.count == 16)
            #expect(AvatarModel.preObjectToWorld(s) == AvatarModel.defaultPreObjectToWorld)
            #expect(AvatarPreset.matching(s) == preset)
        }
    }

    @Test func presetsAreDistinct() {
        #expect(Set(AvatarPreset.all.map(\.id)).count == AvatarPreset.all.count)
        for (i, a) in AvatarPreset.all.enumerated() {
            for b in AvatarPreset.all[(i + 1)...] { #expect(!a.sameLook(as: b)) }
        }
    }

    @Test func theRobotGoesUpAsAnUpload() throws {
        let url = AvatarModel.uploadedDefaultModelURL
        #expect(url.hasPrefix("xbot_bmesh_") && url.hasSuffix(".bmesh"))
        #expect(url != AvatarModel.serverDefaultModelURL)
        // Settings worn before this, naming the server's own copy, move to the upload.
        var old = AvatarPreset.all[1].settings
        old.modelURL = AvatarModel.serverDefaultModelURL
        let fixed = try #require(AvatarModel.repaired(old))
        #expect(fixed == AvatarPreset.all[1].settings)
        #expect(AvatarModel.repaired(fixed) == nil)
        #expect(AvatarModel.repaired(AvatarSettings()) == nil)
    }

    @Test func defaultModelURLs() {
        #expect(AvatarModel.isDefaultModel(""))
        #expect(AvatarModel.isDefaultModel("xbot.bmesh"))
        #expect(AvatarModel.isDefaultModel("xbot_glb_3242545562312850498.bmesh"))
        #expect(AvatarModel.isDefaultModel(AvatarModel.uploadedDefaultModelURL))
        #expect(!AvatarModel.isDefaultModel("meebit_vrm_123.bmesh"))
    }

    @Test func ownColoursAreReadBack() throws {
        var preset = AvatarPreset.all[3]
        preset.body = SIMD3(0.1, 0.2, 0.3)
        let colours = try #require(AvatarPreset.colours(of: preset.settings))
        #expect(colours.sameLook(as: preset))
        #expect(AvatarPreset.matching(preset.settings) == nil)
        #expect(AvatarPreset.colours(of: AvatarSettings(modelURL: "meebit_vrm_123.bmesh")) == nil)
    }

    @Test func settingsSurviveBeingKept() throws {
        let s = AvatarPreset.all[1].settings
        #expect(try AvatarSettings.decode(s.encoded) == s)
    }

    #if canImport(RealityKit)
    @Test func robotsInTheirOwnColoursUseTheBundledMesh() {
        #expect(AvatarRenderer.defaultModelInOwnColours(AvatarPreset.all[1].settings))
        #expect(!AvatarRenderer.defaultModelInOwnColours(AvatarSettings()))
        #expect(!AvatarRenderer.defaultModelInOwnColours(AvatarSettings(modelURL: "meebit_vrm_123.bmesh", materials: [WorldMaterial()])))
    }
    #endif
}
