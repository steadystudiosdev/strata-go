#if os(iOS)
import SwiftUI
import Photos
import RealityKit
import SubstrataNet

/// Saves photos to the phone's photo library (add-only access, asked for the first time).
enum PhotoLibrary {
    enum Result: Equatable { case saved, notAllowed, failed(String) }

    static func save(_ image: UIImage) async -> Result {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { return .notAllowed }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAsset(from: image)
            }
            return .saved
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}

/// A photo just taken, waiting to be kept or uploaded.
struct TakenPhoto: Identifiable {
    let id = UUID()
    let image: UIImage
    /// Where the camera was and which way it looked, for the photo's page on the website.
    let cameraPosition: SIMD3<Double>
    let cameraAngles: SIMD3<Double>
}

enum PhotoCapture {
    /// What the 3D view shows now, without the buttons over it: RealityKit's own snapshot of
    /// the view that draws it, or else the whole window.
    @MainActor
    static func snapshot() async -> UIImage? {
        guard let window = UIApplication.shared.connectedScenes
            .compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first else { return nil }
        if let arView = findARView(in: window) {
            let image: UIImage? = await withCheckedContinuation { continuation in
                arView.snapshot(saveToHDR: false) { continuation.resume(returning: $0) }
            }
            if let image { return image }
        }
        let renderer = UIGraphicsImageRenderer(bounds: window.bounds)
        return renderer.image { _ in
            _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
    }

    @MainActor
    private static func findARView(in view: UIView) -> ARView? {
        if let arView = view as? ARView { return arView }
        for child in view.subviews {
            if let found = findARView(in: child) { return found }
        }
        return nil
    }
}

/// Photo mode's controls: the shutter, and a way out. Everything else is hidden so the world
/// fills the screen; drag to frame the shot.
struct PhotoModeControls: View {
    let selfie: Bool
    let toggleSelfie: () -> Void
    let close: () -> Void
    let shoot: () -> Void

    var body: some View {
        ZStack {
            VStack {
                HStack {
                    Label("Photo mode", systemImage: "camera.fill")
                        .font(.callout.weight(.semibold))
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(Color.black.opacity(0.4), in: Capsule())
                        .foregroundStyle(.white)
                    Spacer()
                    RoundButton(systemImage: "xmark", label: "Leave Photo Mode", size: 44, action: close)
                }
                HStack {
                    Spacer()
                    // Desktop's selfie mode: the camera turns round to face us.
                    RoundButton(systemImage: "arrow.triangle.2.circlepath.camera", label: selfie ? "Back Camera" : "Selfie",
                                size: 44, highlighted: selfie, action: toggleSelfie)
                }
                Spacer()
            }
            .padding()
            VStack {
                Spacer()
                Button(action: shoot) {
                    ZStack {
                        Circle().strokeBorder(.white, lineWidth: 4).frame(width: 72, height: 72)
                        Circle().fill(.white).frame(width: 58, height: 58)
                    }
                    .shadow(color: .black.opacity(0.3), radius: 6)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Take Photo")
                .padding(.bottom, 20)
            }
        }
    }
}

/// The photo just taken: add a caption and upload it to the server's photo gallery, or share
/// or save it.
struct PhotoReview: View {
    @EnvironmentObject private var session: WorldSession
    @Environment(\.dismiss) private var dismiss
    let photo: TakenPhoto
    @State private var caption = ""
    @State private var state = UploadState.idle
    /// Whether the photo went into the photo library, once tried.
    @State private var saved: PhotoLibrary.Result?

    enum UploadState: Equatable {
        case idle, uploading, done
        case failed(String)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    // Small enough that the caption and Upload show without scrolling, even on
                    // a phone held sideways.
                    Image(uiImage: photo.image)
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .frame(maxHeight: 180)
                    savedNote
                    TextField("Caption", text: $caption, axis: .vertical)
                        .lineLimit(1...3)
                        .padding(10)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                        .disabled(state == .uploading || state == .done)
                    uploadSection
                }
                .padding()
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
            // Every photo goes straight into the Photos app, as a camera's would.
            .task { if saved == nil { saved = await PhotoLibrary.save(photo.image) } }
            .navigationTitle("Photo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    ShareLink(item: Image(uiImage: photo.image),
                              preview: SharePreview(caption.isEmpty ? "Substrata photo" : caption, image: Image(uiImage: photo.image)))
                }
            }
        }
    }

    @ViewBuilder private var savedNote: some View {
        switch saved {
        case .none:
            HStack { ProgressView(); Text("Saving to Photos…").foregroundStyle(.secondary) }
                .font(.footnote)
        case .saved?:
            Label("Saved to your Photos app", systemImage: "checkmark.circle.fill")
                .font(.footnote)
                .foregroundStyle(.green)
        case .notAllowed?:
            VStack(spacing: 6) {
                Label("Not saved: \(AppName.display) isn't allowed to add to Photos.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
            }
            .font(.footnote)
        case .failed(let message)?:
            Label("Not saved to Photos: \(message)", systemImage: "exclamationmark.triangle.fill")
                .font(.footnote)
                .foregroundStyle(.orange)
        }
    }

    @ViewBuilder private var uploadSection: some View {
        switch state {
        case .done:
            Label("Uploaded to \(session.connectedHost)/photos", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .uploading:
            HStack {
                ProgressView()
                Text("Uploading…").foregroundStyle(.secondary)
            }
        case .idle, .failed:
            if case .failed(let message) = state {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
            Button {
                upload()
            } label: {
                Label("Upload to \(session.connectedHost)", systemImage: "icloud.and.arrow.up")
                    .fontWeight(.semibold)
                    .frame(maxWidth: .infinity, minHeight: 28)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(session.loggedInUser == nil)
            if session.loggedInUser == nil {
                Text("Log in to upload photos.").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func upload() {
        guard let jpeg = photo.image.jpegData(compressionQuality: 0.9) else {
            state = .failed("Couldn't make a JPEG of the photo.")
            return
        }
        state = .uploading
        Task {
            do {
                try await session.uploadPhoto(jpeg: [UInt8](jpeg), caption: caption,
                                              cameraPosition: photo.cameraPosition, cameraAngles: photo.cameraAngles)
                state = .done
                Haptics.success()
            } catch {
                state = .failed("\(error)")
                Haptics.failure()
            }
        }
    }
}
#endif
