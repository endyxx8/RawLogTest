import AVFoundation
import SwiftUI

@main
struct RawLogTestApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView().preferredColorScheme(.dark)
        }
    }
}

struct ContentView: View {
    @StateObject private var camera = CameraController()

    var body: some View {
        VStack(spacing: 10) {
            CameraPreview(session: camera.session)
                .aspectRatio(3.0 / 4.0, contentMode: .fit)
                .frame(maxHeight: 340)
                .clipShape(RoundedRectangle(cornerRadius: 12))

            Text(camera.status)
                .font(.headline)
                .multilineTextAlignment(.center)

            HStack {
                Button("1. Změřit RAW") { camera.runBenchmark() }
                Button("2. Natočit klip") { camera.recordClip() }
            }
            .buttonStyle(.borderedProminent)
            .disabled(!camera.isReady || camera.isBusy)

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    options.disabled(camera.isBusy)
                    HStack {
                        if let url = camera.clipURL { ShareLink("Klip", item: url) }
                        if let url = camera.reportURL { ShareLink("Report", item: url) }
                    }
                    .buttonStyle(.bordered)
                    Text(camera.report.joined(separator: "\n"))
                        .font(.caption2.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding()
        .onAppear { camera.start() }
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Záznam", selection: $camera.settings.target) {
                ForEach(LogTarget.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            Picker("Rozlišení", selection: $camera.settings.size) {
                ForEach(OutputSize.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            HStack {
                Picker("Kodek", selection: $camera.settings.codec) {
                    ForEach(camera.codecs) { Text($0.rawValue).tag($0) }
                }
                Picker("Fps", selection: $camera.settings.fps) {
                    ForEach([24, 25, 30], id: \.self) { Text("\($0) fps").tag($0) }
                }
                Picker("Délka", selection: $camera.settings.seconds) {
                    ForEach([5, 10, 30], id: \.self) { Text("\($0) s").tag($0) }
                }
            }
            HStack {
                Text("Expozice \(camera.exposureBias, specifier: "%+.1f")").font(.caption)
                Slider(value: $camera.exposureBias, in: -3...1, step: 0.5) { editing in
                    if !editing { camera.applyExposureBias() }
                }
            }
        }
    }
}

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspect
        return view
    }

    func updateUIView(_ view: PreviewView, context: Context) {}
}
