import SwiftUI
import UniformTypeIdentifiers
import SubstrataProtocol
import SubstrataAssets
import SubstrataRender

/// Choose the avatar you appear as. Pick one of the ready-made avatars (upstream's default
/// robot, in its own colours or others), one you wore before, or a VRM or GLB file of your
/// own; see it turn in the preview; then wear it. The server keeps the choice with your
/// account, so everyone sees it and it follows you between sessions and devices, as with the
/// desktop client's Avatar Settings.
struct AvatarSettingsView: View {
    @EnvironmentObject private var session: WorldSession
    @State private var picking = false
    @State private var step: Step = .idle
    /// What the preview shows, when it isn't what you wear now.
    @State private var candidate: AvatarSettings?
    /// The files a candidate from a file brings, uploaded when it is worn.
    @State private var candidateFiles: [String: [UInt8]] = [:]
    /// What the candidate from a file is, for its details.
    @State private var candidateInfo: FileInfo?
    @State private var gesture: AvatarGesture?
    @State private var history = AvatarHistory.load()

    struct FileInfo: Equatable {
        var fileName: String
        var bytes: Int
        var triangles: Int
        var textures: Int
        var isVRM: Bool
    }

    enum Step: Equatable {
        case idle
        case importing(String)
        case failed(String)
        case wearing
    }

    /// The file types offered: VRM, and glTF binary.
    static let fileTypes: [UTType] = [
        UTType(filenameExtension: "vrm"), UTType(filenameExtension: "glb"), UTType("org.khronos.gltf-binary"),
    ].compactMap { $0 }

    /// Larger files are refused before reading. Upstream's server takes up to 1 GB, but a phone
    /// avatar that size would never load for anyone.
    static let maxFileBytes = 150_000_000

    /// Gestures worth trying in the preview, Idle first.
    static let previewGestures: [AvatarGesture?] = [nil] + ["Waving 1", "Dancing", "Clapping", "Excited", "Quick Informal Bow"]
        .compactMap { name in AvatarGesture.defaults.first { $0.gesture.name == name }?.gesture }

    private var worn: AvatarSettings { session.loggedInUser?.avatarSettings ?? AvatarSettings() }
    private var shown: AvatarSettings { candidate ?? worn }
    private var isNew: Bool { candidate != nil && candidate != worn }

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width > geometry.size.height
            if wide {
                HStack(spacing: 0) {
                    previewPanel
                        .frame(width: min(geometry.size.width * 0.4, 420))
                    Divider()
                    choices
                }
            } else {
                VStack(spacing: 0) {
                    previewPanel
                        .frame(height: min(geometry.size.height * 0.42, 380))
                    Divider()
                    choices
                }
            }
        }
        .navigationTitle("Avatar")
        .fileImporter(isPresented: $picking, allowedContentTypes: Self.fileTypes) { result in
            switch result {
            case .success(let url): load(url)
            case .failure(let error): step = .failed(error.localizedDescription)
            }
        }
        .onAppear { history = AvatarHistory.remember(worn, in: history) }
        .onChange(of: session.loggedInUser?.avatarSettings) { _, new in
            if let new { history = AvatarHistory.remember(new, in: history) }
        }
    }

    // MARK: - Preview

    private var previewPanel: some View {
        ZStack(alignment: .bottom) {
            LinearGradient(colors: [Color(red: 0.62, green: 0.75, blue: 0.9), Color(red: 0.9, green: 0.93, blue: 0.96)],
                           startPoint: .top, endPoint: .bottom)
            AvatarPreview(settings: shown, loader: session.sharedResourceLoader(), gesture: gesture)
            VStack(spacing: 8) {
                Text(Self.title(of: shown))
                    .font(.headline)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(.thinMaterial, in: Capsule())
                Picker("Pose", selection: $gesture) {
                    ForEach(Self.previewGestures, id: \.self) { g in
                        Text(g.map(Self.gestureTitle) ?? "Idle").tag(g)
                    }
                }
                .pickerStyle(.menu)
                .padding(.horizontal, 6)
                .background(.thinMaterial, in: Capsule())
                wearBar
            }
            .padding(12)
        }
        .clipped()
    }

    @ViewBuilder private var wearBar: some View {
        if session.loggedInUser == nil {
            Text("Log in to wear an avatar.")
                .font(.footnote)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(.thinMaterial, in: Capsule())
        } else if step == .wearing {
            ProgressView("Wearing…")
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(.thinMaterial, in: Capsule())
        } else if isNew, let candidate {
            HStack {
                Button("Back") {
                    self.candidate = nil
                    candidateFiles = [:]
                    candidateInfo = nil
                }
                .buttonStyle(.bordered)
                Button("Wear This Avatar") { wear(candidate, files: candidateFiles) }
                    .buttonStyle(.borderedProminent)
                    .bold()
            }
        } else {
            Label("You're wearing this", systemImage: "checkmark.circle.fill")
                .font(.footnote)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(.thinMaterial, in: Capsule())
        }
    }

    // MARK: - Choices

    private var choices: some View {
        Form {
            Section {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 64), spacing: 12)], spacing: 12) {
                    ForEach(AvatarPreset.all) { preset in
                        PresetSwatch(preset: preset, selected: AvatarPreset.matching(shown) == preset) {
                            choose(preset.settings)
                        }
                    }
                }
                .padding(.vertical, 6)
            } header: {
                Text("Default avatars")
            } footer: {
                Text("Substrata's default avatar, as on desktop and web, and the same robot in other colours. Everyone sees the colours you choose.")
            }

            if let colours = AvatarPreset.colours(of: shown) {
                Section("Your own colours") {
                    ColorPicker("Body", selection: colourBinding(colours, \.body), supportsOpacity: false)
                    ColorPicker("Joints", selection: colourBinding(colours, \.joints), supportsOpacity: false)
                    LabeledContent("Shine") {
                        Slider(value: shineBinding(colours), in: 0...1)
                            .frame(maxWidth: 220)
                    }
                }
            }

            let others = history.filter { !AvatarModel.isDefaultModel($0.modelURL) }
            if !others.isEmpty {
                Section {
                    ForEach(others, id: \.self) { settings in
                        Button {
                            choose(settings)
                        } label: {
                            HStack {
                                Label(Self.title(of: settings), systemImage: "person.fill")
                                Spacer()
                                if settings == worn {
                                    Text("Wearing").font(.footnote).foregroundStyle(.secondary)
                                } else if settings == candidate {
                                    Image(systemName: "eye").foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .onDelete { offsets in
                        let removed = offsets.map { others[$0] }
                        history = AvatarHistory.forget(removed, in: history)
                    }
                } header: {
                    Text("Your avatars")
                } footer: {
                    Text("Avatars you have worn on this device. They are already on the server, so switching back uploads nothing.")
                }
            }

            Section {
                Button("Choose a VRM or GLB File…") { picking = true }
                    .disabled(isBusy)
                if case .importing(let name) = step {
                    HStack {
                        ProgressView()
                        Text("Reading \(name)…").foregroundStyle(.secondary)
                    }
                }
                if let info = candidateInfo, candidate != nil {
                    LabeledContent("File", value: info.fileName)
                    LabeledContent("Size", value: ByteCountFormatter.string(fromByteCount: Int64(info.bytes), countStyle: .file))
                    LabeledContent("Triangles", value: info.triangles.formatted())
                    LabeledContent("Textures", value: info.textures.formatted())
                    LabeledContent("Kind", value: info.isVRM ? "VRM avatar" : "glTF model")
                }
                if case .failed(let message) = step {
                    Text(message).foregroundStyle(.red)
                }
            } header: {
                Text("Your own avatar file")
            } footer: {
                Text("Avatars made with VRoid Studio, Ready Player Me and similar tools work. Your file is uploaded to the server when you wear it.")
            }
        }
    }

    private var isBusy: Bool {
        switch step {
        case .importing, .wearing: true
        default: false
        }
    }

    /// Previews these settings (no files to upload: they are a robot or already on the server).
    private func choose(_ settings: AvatarSettings) {
        candidate = settings == worn ? nil : settings
        candidateFiles = [:]
        candidateInfo = nil
        if case .failed = step { step = .idle }
    }

    private func colourBinding(_ colours: AvatarPreset, _ part: WritableKeyPath<AvatarPreset, SIMD3<Float>>) -> Binding<CGColor> {
        Binding {
            let c = colours[keyPath: part]
            return CGColor(srgbRed: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: 1)
        } set: { new in
            var edited = colours
            edited[keyPath: part] = Self.srgb(new)
            choose(edited.settings)
        }
    }

    private func shineBinding(_ colours: AvatarPreset) -> Binding<Float> {
        Binding {
            colours.bodyMetallic
        } set: { new in
            var edited = colours
            edited.bodyMetallic = new
            // Shinier metal is smoother, as the gold robot.
            edited.bodyRoughness = 0.5 - 0.25 * new
            choose(edited.settings)
        }
    }

    static func srgb(_ colour: CGColor) -> SIMD3<Float> {
        let converted = colour.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil) ?? colour
        let c = converted.components ?? [0.5, 0.5, 0.5]
        func clamp(_ v: CGFloat) -> Float { Float(min(max(v, 0), 1)) }
        if c.count >= 3 { return SIMD3(clamp(c[0]), clamp(c[1]), clamp(c[2])) }
        return SIMD3(repeating: clamp(c.first ?? 0.5))
    }

    static func gestureTitle(_ gesture: AvatarGesture) -> String {
        gesture.name.replacingOccurrences(of: " 1", with: "")
    }

    /// A name for the avatar these settings wear.
    static func title(of settings: AvatarSettings) -> String {
        if let preset = AvatarPreset.matching(settings) { return preset.name }
        if AvatarPreset.colours(of: settings) != nil { return "Your colours" }
        return AvatarHistory.displayName(settings.modelURL)
    }

    static func describe(_ settings: AvatarSettings) -> String { title(of: settings) }

    private func load(_ url: URL) {
        let name = url.lastPathComponent
        step = .importing(name)
        let limit = Self.maxFileBytes
        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> Result<(CustomAvatar, Int), Error> in
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                do {
                    let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    guard size <= limit else { throw AvatarFileError.tooLarge }
                    let bytes = [UInt8](try Data(contentsOf: url))
                    return .success((try CustomAvatar.make(glb: bytes, fileName: name), bytes.count))
                } catch {
                    return .failure(error)
                }
            }.value
            switch result {
            case .success(let (avatar, size)):
                // Into the cache first, so the preview draws it from there without the server.
                let cache = await session.sharedResourceLoader().cache
                for (url, data) in avatar.files { try? await cache.store(data, for: url) }
                candidate = avatar.settings
                candidateFiles = avatar.files
                candidateInfo = FileInfo(fileName: name, bytes: size, triangles: avatar.triangleCount,
                                         textures: avatar.files.count - 1, isVRM: avatar.isVRM)
                step = .idle
            case .failure(let error):
                step = .failed("Couldn't use \(name): \(error)")
            }
        }
    }

    private func wear(_ settings: AvatarSettings, files: [String: [UInt8]]) {
        step = .wearing
        Task {
            let worn = await session.wearAvatar(settings, files: files)
            if worn {
                history = AvatarHistory.remember(settings, in: history)
                candidate = nil
                candidateFiles = [:]
                candidateInfo = nil
                step = .idle
            } else {
                step = .failed("Couldn't change your avatar. Check that you're connected and logged in.")
            }
        }
    }
}

/// A round swatch of a robot's colours: its body, ringed by its joints.
private struct PresetSwatch: View {
    let preset: AvatarPreset
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                ZStack {
                    Circle().fill(colour(preset.joints))
                    Circle().fill(colour(preset.body)).padding(7)
                    if preset.bodyMetallic > 0.4 {
                        Circle().fill(LinearGradient(colors: [.white.opacity(0.45), .clear], startPoint: .topLeading, endPoint: .center))
                            .padding(7)
                    }
                }
                .frame(width: 46, height: 46)
                .overlay(Circle().stroke(selected ? Color.accentColor : .secondary.opacity(0.3), lineWidth: selected ? 3 : 1).padding(-3))
                Text(preset.name)
                    .font(.caption2)
                    .lineLimit(1)
                    .foregroundStyle(selected ? Color.accentColor : .primary)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(preset.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func colour(_ c: SIMD3<Float>) -> Color {
        Color(.sRGB, red: Double(c.x), green: Double(c.y), blue: Double(c.z))
    }
}

/// The avatars worn on this device, newest first, so you can switch back without the file.
enum AvatarHistory {
    static let key = "SubstrataAvatarHistory"
    static let limit = 8

    static func load() -> [AvatarSettings] {
        let stored = UserDefaults.standard.array(forKey: key) as? [Data] ?? []
        return stored.compactMap { try? AvatarSettings.decode([UInt8]($0)) }
    }

    private static func save(_ list: [AvatarSettings]) {
        UserDefaults.standard.set(list.map { Data($0.encoded) }, forKey: key)
    }

    /// Adds a custom model to the front. Robots are left out: they are always offered.
    static func remember(_ settings: AvatarSettings, in list: [AvatarSettings]) -> [AvatarSettings] {
        guard !AvatarModel.isDefaultModel(settings.modelURL) else { return list }
        var list = list.filter { $0.modelURL != settings.modelURL }
        list.insert(settings, at: 0)
        list = Array(list.prefix(limit))
        save(list)
        return list
    }

    static func forget(_ removed: [AvatarSettings], in list: [AvatarSettings]) -> [AvatarSettings] {
        let list = list.filter { !removed.contains($0) }
        save(list)
        return list
    }

    /// "meebit_vrm_1234567.bmesh" → "meebit.vrm": the file name the model was made from.
    static func displayName(_ url: String) -> String {
        var name = url
        if let dot = name.lastIndex(of: ".") { name = String(name[..<dot]) }
        if let underscore = name.lastIndex(of: "_"), name[name.index(after: underscore)...].allSatisfy(\.isNumber),
           underscore != name.startIndex {
            name = String(name[..<underscore])
        }
        for ext in ["vrm", "glb", "gltf"] where name.hasSuffix("_" + ext) {
            name = String(name.dropLast(ext.count + 1)) + "." + ext
        }
        return name.isEmpty ? url : name
    }
}

enum AvatarFileError: Error, CustomStringConvertible {
    case tooLarge
    var description: String { "the file is larger than 150 MB" }
}
