#if os(iOS)
import SwiftUI
import UIKit
import QuartzCore

/// How much of the screen's resolution the 3D view is drawn at. When the phone is hot the
/// frame rate follows the number of pixels drawn, so the view drops to 75% each
/// way (and no further: 60% was too soft) when it is warm (thermal state above Nominal) and slow, and comes back when it cools (`AdaptiveRenderScale`).
///
/// `-SubstrataRenderScale 0.75` fixes the scale, `auto` asks for the automatic one, and `1`
/// turns it off. Benchmarks draw at full resolution unless told otherwise, so their runs can
/// be compared with each other.
enum RenderScale {
    enum Mode: Equatable { case off, automatic, fixed(Double) }

    static let mode: Mode = chooseMode(argument: UserDefaults.standard.string(forKey: "SubstrataRenderScale"),
                                 benchmarking: BenchmarkConfig.current != nil)

    static func chooseMode(argument: String?, benchmarking: Bool) -> Mode {
        guard let argument, !argument.isEmpty else { return benchmarking ? .off : .automatic }
        if argument.lowercased() == "auto" { return .automatic }
        guard let v = Double(argument), v > 0, v < 1 else { return .off }
        return .fixed(max(v, 0.25))
    }

    /// The scale a fixed mode asks for, or nil.
    static var requested: Double? {
        if case let .fixed(v) = mode { return v }
        return nil
    }

    /// With a scale asked for, says in the benchmark log how big RealityKit's drawables are
    /// once the view has settled, so a run shows whether fewer pixels really were drawn.
    @MainActor
    static func logDrawable() async {
        guard let scale = requested else { return }
        try? await Task.sleep(for: .seconds(3))
        var sizes: [String] = []
        for case let windowScene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in windowScene.windows {
                for view in metalViews(in: window) {
                    let size = (view.layer as? CAMetalLayer)?.drawableSize ?? .zero
                    sizes.append("\(type(of: view)) \(Int(size.width)) x \(Int(size.height)) in \(Int(view.bounds.width)) x \(Int(view.bounds.height)) pt")
                }
            }
        }
        BenchmarkLog.note("render scale \(scale): " + (sizes.isEmpty ? "no Metal view found" : sizes.joined(separator: "; ")))
    }

    @MainActor
    private static func metalViews(in view: UIView) -> [UIView] {
        var result: [UIView] = view.layer is CAMetalLayer ? [view] : []
        for child in view.subviews { result += metalViews(in: child) }
        return result
    }
}

/// When objects are drawn with their cheaper baked light (`BakedLight`): one shade per part
/// from RealityKit's unlit material, with no shadows on them and no reflections. Worth 9 to
/// 12 fps on a throttled phone, and nothing on a cool one, which holds 60 with the full look.
/// So it comes on when the phone is warm and slow, before the resolution goes down, and goes
/// off again when the phone has cooled (`AdaptiveRenderScale`).
///
/// `-SubstrataBakedLight YES` keeps it on, `auto` asks for the automatic one, and `NO` turns
/// it off. Benchmarks leave it off unless told otherwise, so their runs can be compared.
///
/// To measure the switch itself on a loaded scene, `-SubstrataBakedLightAt 25` turns it on
/// that many seconds after the first frame and says in the benchmark log how long the frames
/// around it took.
enum BakedLightMode: Equatable {
    case off, automatic, always, at(Double)

    static let current = choose(argument: UserDefaults.standard.string(forKey: "SubstrataBakedLight"),
                                benchmarking: BenchmarkConfig.current != nil)

    static func choose(argument: String?, benchmarking: Bool) -> BakedLightMode {
        let at = UserDefaults.standard.double(forKey: "SubstrataBakedLightAt")
        if at > 0 { return .at(at) }
        guard let argument = argument?.lowercased(), !argument.isEmpty else { return benchmarking ? .off : .automatic }
        switch argument {
        case "auto": return .automatic
        case "yes", "true", "1", "always": return .always
        default: return .off
        }
    }
}

/// Lays the 3D view out at `scale` of its space and stretches it back to fill it, so
/// RealityKit draws that share of the pixels each way and the system scales the picture up.
/// Setting the Metal view's content scale didn't work: RealityKit sizes its drawable itself,
/// at the screen's native scale. Touches arrive in the full-size space, as without it.
/// `active` is fixed for the life of the view: changing it would build the 3D view again.
struct RenderScaleModifier: ViewModifier {
    let scale: Double
    let active: Bool

    func body(content: Content) -> some View {
        if active {
            GeometryReader { geometry in
                content
                    .frame(width: geometry.size.width * scale, height: geometry.size.height * scale)
                    .scaleEffect(1 / scale, anchor: .topLeading)
                    .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            }
        } else {
            content
        }
    }
}

/// Rain and snow in the 3D view (`PrecipitationRenderer`). `-SubstrataSnow always` shows
/// upstream's default light snow even in a world that has none switched on, and
/// `-SubstrataSnow off` none at all. Otherwise the world's settings decide, as on desktop.
/// `-SubstrataSnowCover` takes the same for the snow lying on the ground and roofs.
enum PrecipitationMode: Hashable {
    case world, always, off

    static let current = choose(argument: UserDefaults.standard.string(forKey: "SubstrataSnow"))
    static let currentCover = choose(argument: UserDefaults.standard.string(forKey: "SubstrataSnowCover"))

    static func choose(argument: String?) -> PrecipitationMode {
        switch argument?.lowercased() {
        case "always", "yes", "true", "1": .always
        case "off", "no", "false", "0": .off
        default: .world
        }
    }
}
#endif
