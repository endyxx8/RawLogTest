import AVFoundation
import AVKit
import CoreMotion
import SwiftUI

/// Obraz z kamery. Pod náhledem z RAW leží běžný náhled iOS pro režim Kamera.
struct PreviewSurface: UIViewRepresentable {
    @ObservedObject var engine: CameraEngine
    let showsCamera: Bool
    /// Kolikrát je snímek senzoru širší než natáčený výřez.
    let overscan: CGFloat
    /// Nasazený anamorfot: kolikrát se roztáhne šířka senzoru.
    var squeeze: CGFloat = 1

    func makeUIView(context: Context) -> Surface { Surface(engine: engine) }

    func updateUIView(_ view: Surface, context: Context) {
        view.overscan = overscan
        view.squeeze = squeeze
        view.metal.isHidden = showsCamera
        if engine.monitor.paused != showsCamera { engine.monitor.paused = showsCamera }
        view.setNeedsLayout()
    }

    final class MetalView: UIView {
        override class var layerClass: AnyClass { CAMetalLayer.self }
    }

    final class Surface: UIView {
        let metal = MetalView()
        private let cameraLayer: AVCaptureVideoPreviewLayer
        private weak var engine: CameraEngine?
        private var observer: NSObjectProtocol?
        var overscan: CGFloat = 1
        var squeeze: CGFloat = 1

        init(engine: CameraEngine) {
            self.engine = engine
            cameraLayer = AVCaptureVideoPreviewLayer(session: engine.hardware.session)
            super.init(frame: .zero)
            clipsToBounds = true
            backgroundColor = .black
            cameraLayer.videoGravity = .resizeAspectFill
            layer.addSublayer(cameraLayer)
            metal.isUserInteractionEnabled = false
            if let layer = metal.layer as? CAMetalLayer {
                layer.device = engine.monitor.device
                layer.pixelFormat = .bgra8Unorm
                layer.isOpaque = true
                engine.monitor.attach(layer)
            }
            addSubview(metal)

            // Otočení o 180 stupňů nezmění rozměry, layout by o něm nevěděl.
            UIDevice.current.beginGeneratingDeviceOrientationNotifications()
            observer = NotificationCenter.default.addObserver(
                forName: UIDevice.orientationDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                for delay in [0.1, 0.5] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { self?.updateOrientation() }
                }
            }
            // Nahrávat jde i tlačítky hlasitosti.
            let buttons = AVCaptureEventInteraction { [weak engine] event in
                if event.phase == .ended { engine?.toggleRecording() }
            }
            buttons.isEnabled = true
            addInteraction(buttons)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) se nepoužívá") }

        deinit {
            if let observer { NotificationCenter.default.removeObserver(observer) }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            setNeedsLayout()
            updateOrientation()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            metal.frame = bounds
            let scale = window?.screen.scale ?? traitCollection.displayScale
            engine?.monitor.resize(to: CGSize(width: (bounds.width * scale).rounded(),
                                              height: (bounds.height * scale).rounded()))
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            // Náhled iOS neumí anamorfot narovnat sám. Vrstva se vyplní do staženého tvaru a pak se roztáhne
            // podél šířky senzoru: naležato vodorovně, na výšku svisle.
            let wide = bounds.width >= bounds.height
            let sx: CGFloat = wide ? max(squeeze, 1) : 1, sy: CGFloat = wide ? 1 : max(squeeze, 1)
            cameraLayer.transform = CATransform3DIdentity
            cameraLayer.bounds = CGRect(x: 0, y: 0, width: bounds.width * overscan / sx,
                                        height: bounds.height * overscan / sy)
            cameraLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
            cameraLayer.transform = CATransform3DMakeScale(sx, sy, 1)
            CATransaction.commit()
            updateOrientation()
        }

        private func updateOrientation() {
            guard let orientation = window?.windowScene?.interfaceOrientation else { return }
            let turns: Int
            switch orientation {
            case .landscapeRight: turns = 0
            case .landscapeLeft: turns = 2
            case .portraitUpsideDown: turns = 3
            default: turns = 1
            }
            if let engine, engine.quarterTurns != turns { engine.quarterTurns = turns }
            let angle = CGFloat(turns * 90)
            if let connection = cameraLayer.connection, connection.videoRotationAngle != angle,
               connection.isVideoRotationAngleSupported(angle) {
                connection.videoRotationAngle = angle
            }
        }
    }
}

// MARK: Mřížka a výřezy

struct GridOverlay: View {
    let style: GridStyle?
    let cross: Bool

    var body: some View {
        Canvas { context, size in
            var path = Path()
            func vertical(_ f: Double) {
                path.move(to: CGPoint(x: size.width * f, y: 0))
                path.addLine(to: CGPoint(x: size.width * f, y: size.height))
            }
            func horizontal(_ f: Double) {
                path.move(to: CGPoint(x: 0, y: size.height * f))
                path.addLine(to: CGPoint(x: size.width, y: size.height * f))
            }
            switch style {
            case .thirds: [1.0 / 3, 2.0 / 3].forEach { vertical($0); horizontal($0) }
            case .golden: [0.382, 0.618].forEach { vertical($0); horizontal($0) }
            case .quarters: [0.25, 0.5, 0.75].forEach { vertical($0); horizontal($0) }
            case .diagonals:
                path.move(to: .zero)
                path.addLine(to: CGPoint(x: size.width, y: size.height))
                path.move(to: CGPoint(x: size.width, y: 0))
                path.addLine(to: CGPoint(x: 0, y: size.height))
            case nil: break
            }
            if cross {
                let c = CGPoint(x: size.width / 2, y: size.height / 2)
                path.move(to: CGPoint(x: c.x - 12, y: c.y))
                path.addLine(to: CGPoint(x: c.x + 12, y: c.y))
                path.move(to: CGPoint(x: c.x, y: c.y - 12))
                path.addLine(to: CGPoint(x: c.x, y: c.y + 12))
            }
            // Tmavý podklad drží čáry čitelné i na světlé obloze.
            context.stroke(path, with: .color(.black.opacity(0.35)), lineWidth: 2)
            context.stroke(path, with: .color(.white.opacity(0.65)), lineWidth: 0.75)
        }
    }
}

/// Ukáže, co zbyde po oříznutí. Okolí jde ztmavit od nuly až po černé pruhy.
struct GuideOverlay: View {
    let aspect: GuideAspect
    let dim: Double
    let line: Bool

    var body: some View {
        Canvas { context, size in
            let fit = aspect.fit(width: size.width, height: size.height)
            let frame = CGRect(x: (size.width - fit.width) / 2, y: (size.height - fit.height) / 2,
                               width: fit.width, height: fit.height)
            var outside = Path(CGRect(origin: .zero, size: size))
            outside.addRect(frame)
            context.fill(outside, with: .color(.black.opacity(dim)), style: FillStyle(eoFill: true))
            if line {
                context.stroke(Path(frame.insetBy(dx: 0.5, dy: 0.5)), with: .color(.white.opacity(0.85)), lineWidth: 1)
            }
        }
    }
}

// MARK: Vodováha

final class LevelModel: ObservableObject {
    @Published var degrees = 0.0
    private var motion: CMMotionManager { Motion.manager } // jeden správce pro celou aplikaci

    func start() {
        guard motion.isDeviceMotionAvailable, !motion.isDeviceMotionActive else { return }
        motion.deviceMotionUpdateInterval = 1.0 / 20
        motion.startDeviceMotionUpdates(to: .main) { [weak self] data, _ in
            guard let self, let g = data?.gravity, abs(g.z) < 0.92 else { return }
            let angle = atan2(g.x, -g.y) * 180 / .pi
            // Odchylka od nejbližší čtvrtotáčky, takže funguje na výšku i na šířku.
            let off = angle - (angle / 90).rounded() * 90
            if abs(off - self.degrees) > 0.05 { self.degrees = off }
        }
    }

    func stop() { motion.stopDeviceMotionUpdates() }
}

struct LevelOverlay: View {
    @StateObject private var model = LevelModel()

    var body: some View {
        let straight = abs(model.degrees) < 0.6
        HStack(spacing: 46) {
            Capsule().frame(width: 60, height: 2)
            Capsule().frame(width: 60, height: 2)
        }
        .foregroundStyle(straight ? Color.green : Color.white)
        .rotationEffect(.degrees(straight ? 0 : -model.degrees))
        .shadow(color: .black.opacity(0.6), radius: 1)
        .onAppear { model.start() }
        .onDisappear { model.stop() }
    }
}

// MARK: Histogram

struct HistogramView: View {
    let bins: [UInt32]
    /// Kde v logu leží přepal senzoru.
    let clipCode: Double

    var body: some View {
        Canvas { context, size in
            guard bins.count == 512 else { return }
            // Krajní sloupce nesmějí srazit zbytek grafu.
            var highest: UInt32 = 1
            for channel in 0..<3 {
                for i in 1..<127 { highest = max(highest, bins[channel * 128 + i]) }
            }
            let top = Double(highest)
            let colors: [Color] = [.red, .green, .blue]
            context.blendMode = .screen
            for channel in 0..<3 {
                var path = Path()
                path.move(to: CGPoint(x: 0, y: size.height))
                for i in 0..<128 {
                    let share = Double(bins[channel * 128 + i]) / top
                    let value = min(1, share.squareRoot())
                    path.addLine(to: CGPoint(x: size.width * Double(i) / 127, y: size.height * (1 - value)))
                }
                path.addLine(to: CGPoint(x: size.width, y: size.height))
                context.fill(path, with: .color(colors[channel].opacity(0.75)))
            }
            context.blendMode = .normal
            var limit = Path()
            limit.move(to: CGPoint(x: size.width * clipCode, y: 0))
            limit.addLine(to: CGPoint(x: size.width * clipCode, y: size.height))
            context.stroke(limit, with: .color(.red), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
        }
        .padding(4)
        .background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
        .accessibilityLabel("Histogram")
    }
}
