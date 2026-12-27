import SubstrataAssets
import SwiftUI

/// Downloads and decodes the models and textures of the loaded objects, and shows what
/// worked: the Phase 5 check that every resource in a world decodes on device. Stands in for
/// the 3D view until the renderer arrives.
struct AssetCheckView: View {
    @EnvironmentObject private var session: WorldSession
    /// Mirrors `session.checksAssets` for the toggle.
    @State private var checking = false

    var body: some View {
        List {
            Section {
                Toggle("Download and check", isOn: $checking)
                if !session.loadsObjects {
                    Button("Turn on objects") { session.setLoadsObjects(true) }
                }
            } footer: {
                Text(footer)
            }

            if session.checksAssets {
                let report = session.assetReport
                let total = report.total
                Section("Progress") {
                    LabeledContent("Resources", value: "\(total.finished.formatted()) of \(total.requested.formatted())")
                    if total.requested > 0 {
                        ProgressView(value: Double(total.finished), total: Double(max(total.requested, 1)))
                    }
                    LabeledContent("Downloaded", value: total.bytes.formatted(.byteCount(style: .file)))
                }

                Section("By kind") {
                    ForEach(ResourceKind.allCases, id: \.self) { kind in
                        if let tally = report.tallies[kind], tally.requested > 0 {
                            KindRow(kind: kind, tally: tally)
                        }
                    }
                }

                if !report.failures.isEmpty {
                    Section("Problems") {
                        ForEach(report.failures) { failure in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(failure.url).font(.callout.monospaced())
                                Text(failure.reason).font(.caption).foregroundStyle(.secondary)
                            }
                            .textSelection(.enabled)
                        }
                    }
                }
            }

            Section {
                Button("Clear Downloaded Files", role: .destructive) { session.clearResourceCache() }
            } footer: {
                Text("Files are kept so they load instantly next time. Clearing makes the next check download everything again.")
            }
        }
        .navigationTitle("Models and Textures")
        .onAppear { checking = session.checksAssets }
        .onChange(of: checking) { _, on in session.setChecksAssets(on) }
    }

    private var footer: String {
        if session.state != .connected { return "Connect to a server first." }
        if !session.loadsObjects { return "Objects are off, so there is nothing to check yet." }
        return "Fetches the model and textures of every loaded object, at the detail level for its distance from the map centre, and decodes each one. Drawing them in 3D comes in the next phase."
    }
}

private struct KindRow: View {
    let kind: ResourceKind
    let tally: AssetChecker.Tally

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(kind.description)
                Spacer()
                Text("\(tally.finished) of \(tally.requested)").foregroundStyle(.secondary).monospacedDigit()
            }
            Text(details).font(.caption).foregroundStyle(tally.failed > 0 ? .red : .secondary)
        }
    }

    private var details: String {
        var parts: [String] = []
        if tally.loaded > 0 { parts.append("\(tally.loaded) \(kind.isDecodable ? "decoded" : "downloaded")") }
        if tally.failed > 0 { parts.append("\(tally.failed) failed to decode") }
        if tally.missing > 0 { parts.append("\(tally.missing) not on server") }
        if tally.unavailable > 0 { parts.append("\(tally.unavailable) unavailable") }
        if tally.skipped > 0 { parts.append("\(tally.skipped) skipped") }
        if !kind.isDecodable && kind != .audio && kind != .video { parts.append("no decoder yet") }
        var text = parts.joined(separator: ", ")
        // Say which file types a mixed kind holds, most common first.
        if [.imageTexture, .otherModel, .other].contains(kind), !tally.extensions.isEmpty {
            let types = tally.extensions.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
                .map { "\($0.key.isEmpty ? "no extension" : $0.key) \($0.value)" }
            text += "\n" + types.joined(separator: ", ")
        }
        return text
    }
}
