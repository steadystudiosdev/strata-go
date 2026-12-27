import SwiftUI

/// How far loading the world around us has got, for the loading screen.
struct LoadingProgress: Equatable {
    /// What the screen says it is doing.
    enum Step: Equatable {
        case connecting
        case receiving(objects: Int)
        case loading(done: Int, left: Int)
        case ready
    }

    var step: Step
    /// 0 to 1.
    var fraction: Double

    /// How long the models and textures near us must have stopped loading before we go in,
    /// as more often follow a moment later.
    static let settleTime: Double = 1.5
    /// Going in after this long anyway, with whatever has loaded.
    static let giveUpTime: Double = 45

    /// - Parameters:
    ///   - connected: whether the session is connected.
    ///   - objectsReceived: whether the server has sent all the objects it had for us.
    ///   - objects: how many objects the session has.
    ///   - shown: models placed in the scene.
    ///   - loading: models and textures still loading near us.
    ///   - quietFor: seconds since `loading` was last above zero.
    ///   - elapsed: seconds since the loading screen opened.
    init(connected: Bool, objectsReceived: Bool, objects: Int, shown: Int, loading: Int,
         quietFor: Double, elapsed: Double) {
        if !connected {
            step = .connecting
            fraction = 0.03
        } else if !objectsReceived && elapsed < Self.giveUpTime {
            step = .receiving(objects: objects)
            // Unknown total: creep towards a third.
            fraction = 0.05 + 0.25 * (1 - 1 / (1 + Double(objects) / 400))
        } else if (loading > 0 || quietFor < Self.settleTime) && elapsed < Self.giveUpTime {
            step = .loading(done: shown, left: loading)
            let total = shown + loading
            fraction = 0.3 + 0.68 * (total == 0 ? 1 : Double(shown) / Double(total))
        } else {
            step = .ready
            fraction = 1
        }
    }

    var isReady: Bool { step == .ready }

    var title: String {
        switch step {
        case .connecting: "Connecting"
        case .receiving(let n): n == 0 ? "Finding the world" : "Receiving the world (\(n.formatted()) objects)"
        case .loading(let done, let left): "Loading what's around you (\(done.formatted()) of \((done + left).formatted()))"
        case .ready: "Ready"
        }
    }

    static let tips = [
        "Drag on the left of the screen to walk, and on the right to look around.",
        "Tap a door, a link or a vehicle to use it.",
        "Everyone you see is a real person, exploring at the same time as you.",
        "Parcels are owned by people who build on them. Look for the parcel number on the map.",
        "Tap the gesture button to wave or dance.",
        "Summon a car, a bike or a hover car to get around faster.",
        "Put the world on your table with AR, from the settings.",
        "Pinch to zoom the camera in or out.",
    ]
}

/// The first screen at launch: pictures of the world and tips while the world loads behind it,
/// before the login screen, so that logging in goes straight into a world that has loaded.
struct PreloadScreen: View {
    /// How far the world behind has got; nil until the 3D view starts loading.
    let progress: LoadingProgress?
    /// After a while, a tap anywhere goes on to the login screen while the world keeps loading.
    let canSkip: Bool
    let skip: () -> Void
    @State private var tipIndex = Int.random(in: 0..<LoadingProgress.tips.count)
    @State private var shotIndex = Int.random(in: 0..<WorldShots.count)

    private var shown: LoadingProgress {
        progress ?? LoadingProgress(connected: false, objectsReceived: false, objects: 0, shown: 0,
                                    loading: 0, quietFor: 0, elapsed: 0)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            WorldShot(index: shotIndex)
                .id(shotIndex)
                .transition(.opacity)
                .ignoresSafeArea()
            LinearGradient(colors: [.black.opacity(0.55), .clear, .black.opacity(0.85)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()

            VStack(spacing: 14) {
                HStack(spacing: 12) {
                    Image("Visor")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 52)
                        .accessibilityHidden(true)
                    Text(AppName.display)
                }
                .font(.largeTitle.weight(.bold))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.5), radius: 8)
                .padding(.top, 12)
                Spacer()
                VStack(spacing: 10) {
                    Text(LoadingProgress.tips[tipIndex])
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .shadow(color: .black.opacity(0.6), radius: 4)
                        .frame(maxWidth: 520, minHeight: 44)
                        .id(tipIndex)
                        .transition(.opacity)
                    ProgressView(value: shown.fraction)
                        .tint(.white)
                        .frame(maxWidth: 420)
                        .animation(.easeOut(duration: 0.4), value: shown.fraction)
                    Text(shown.title)
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.8))
                    Text("Tap anywhere to continue")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.white)
                        .opacity(canSkip ? 1 : 0)
                        .animation(.easeIn(duration: 0.4), value: canSkip)
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 20)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { if canSkip { skip() } }
        .accessibilityAction(named: "Continue") { if canSkip { skip() } }
        .task {
            // Tips every 5 seconds, a new picture every 7.
            var tick = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                tick += 1
                if tick % 5 == 0 {
                    withAnimation(.easeInOut(duration: 0.5)) {
                        tipIndex = (tipIndex + 1) % LoadingProgress.tips.count
                    }
                }
                if tick % 7 == 0 {
                    withAnimation(.easeInOut(duration: 1.2)) {
                        shotIndex = (shotIndex + 1) % WorldShots.count
                    }
                }
            }
        }
    }
}

/// Pictures of the world taken on a phone, in the asset catalogue as LoadingShot1, 2, ...
enum WorldShots {
    static let count = 5
    static func name(_ index: Int) -> String { "LoadingShot\(index % count + 1)" }
}

/// One picture of the world filling the screen, drifting slowly closer.
private struct WorldShot: View {
    let index: Int
    @State private var zoomed = false

    var body: some View {
        GeometryReader { proxy in
            Image(WorldShots.name(index))
                .resizable()
                .scaledToFill()
                .frame(width: proxy.size.width, height: proxy.size.height)
                .scaleEffect(zoomed ? 1.12 : 1.0, anchor: index % 2 == 0 ? .topLeading : .bottomTrailing)
                .clipped()
        }
        .onAppear {
            withAnimation(.linear(duration: 9)) { zoomed = true }
        }
        .accessibilityHidden(true)
    }
}
