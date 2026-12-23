import AVFoundation

struct Lens: Identifiable, Equatable {
    let id: String
    let label: String
    let device: AVCaptureDevice
}

/// Session, objektivy, expozice, bílá a ostření. Všechno se volá jen na `queue`.
final class CameraHardware {
    let session = AVCaptureSession()
    let streamer = RawStreamer()
    let audioOutput = AVCaptureAudioDataOutput()
    let queue = DispatchQueue(label: "camera.session", qos: .userInitiated)

    private(set) var lens: Lens?
    private(set) var rawFormat: OSType = 0
    private(set) var hasAudio = false
    private var input: AVCaptureDeviceInput?
    private var pull: FocusPull?

    private var device: AVCaptureDevice? { lens?.device }

    static func lenses() -> [Lens] {
        let found = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInUltraWideCamera, .builtInWideAngleCamera, .builtInTelephotoCamera],
            mediaType: .video, position: .back).devices
        func tangent(_ d: AVCaptureDevice) -> Double {
            tan(Double(d.activeFormat.videoFieldOfView) * .pi / 360)
        }
        let wide = found.first { $0.deviceType == .builtInWideAngleCamera }
        return found.map { device in
            var label = "1×"
            if let wide, device != wide, tangent(device) > 0 {
                let zoom = (tangent(wide) / tangent(device) * 2).rounded() / 2
                label = zoom == zoom.rounded() ? "\(Int(zoom))×" : String(format: "%.1f×", zoom)
            }
            return Lens(id: device.uniqueID, label: label, device: device)
        }
    }

    // MARK: Start a výběr objektivu

    func start(lens: Lens, microphone: Bool, audioDelegate: AVCaptureAudioDataOutputSampleBufferDelegate,
               audioQueue: DispatchQueue) throws {
        try changeSession {
            self.session.sessionPreset = .photo
            if self.session.canAddOutput(self.streamer.photoOutput) {
                self.session.addOutput(self.streamer.photoOutput)
            }
            if self.session.canAddOutput(self.streamer.videoOutput) {
                self.session.addOutput(self.streamer.videoOutput)
            }
            if microphone, let mic = AVCaptureDevice.default(for: .audio),
               let micInput = try? AVCaptureDeviceInput(device: mic),
               self.session.canAddInput(micInput), self.session.canAddOutput(self.audioOutput) {
                self.session.addInput(micInput)
                self.session.addOutput(self.audioOutput)
                self.audioOutput.setSampleBufferDelegate(audioDelegate, queue: audioQueue)
                self.hasAudio = true
            }
        }
        try select(lens)
        session.startRunning()
        streamer.clock = session.synchronizationClock
    }

    func select(_ next: Lens) throws {
        guard next != lens else { return }
        stopPull()
        let newInput = try AVCaptureDeviceInput(device: next.device)
        let oldInput = input
        var added = false
        try changeSession {
            if let oldInput { self.session.removeInput(oldInput) }
            if self.session.canAddInput(newInput) {
                self.session.addInput(newInput)
                added = true
            } else if let oldInput {
                self.session.addInput(oldInput)
            }
        }
        guard added else { throw SimpleError("Objektiv \(next.label) nejde použít") }
        input = newInput
        lens = next

        let formats = streamer.photoOutput.availableRawPhotoPixelFormatTypes
        guard let format = formats.first(where: { RawProcessor.redPosition($0) != nil }) else {
            rawFormat = 0
            let offered = formats.isEmpty ? "žádná" : formats.map { Self.code($0) }.joined(separator: ", ")
            throw SimpleError("Objektiv \(next.label) nenabízí Bayer RAW. Nabídka: \(offered)")
        }
        rawFormat = format
    }

    /// Nastaví způsob snímání a snímkovou frekvenci. Vrátí false, když iPhone režim neumí.
    func apply(mode: CaptureMode, rate: FrameRate) throws -> Bool {
        guard let device else { throw SimpleError("Kamera neběží") }
        let output = streamer.photoOutput
        if mode.zeroShutterLag && !output.isZeroShutterLagSupported { return false }
        var supported = true
        try changeSession {
            if output.isResponsiveCaptureEnabled && !mode.responsive { output.isResponsiveCaptureEnabled = false }
            if output.isZeroShutterLagSupported { output.isZeroShutterLagEnabled = mode.zeroShutterLag }
            if mode.responsive {
                if output.isResponsiveCaptureSupported {
                    output.isResponsiveCaptureEnabled = true
                } else {
                    supported = false
                }
            }
        }
        guard supported else { return false }
        try withLock(device) {
            let wanted = rate.duration
            let fits = device.activeFormat.videoSupportedFrameRateRanges.contains {
                $0.minFrameDuration <= wanted && wanted <= $0.maxFrameDuration
            }
            guard fits else { return }
            device.activeVideoMinFrameDuration = wanted
            device.activeVideoMaxFrameDuration = wanted
        }
        return true
    }

    /// true = vstup zvuku vybírá iOS, false = aplikace podle nastavení.
    func setAutomaticAudio(_ on: Bool) throws {
        guard session.automaticallyConfiguresApplicationAudioSession != on else { return }
        try changeSession { self.session.automaticallyConfiguresApplicationAudioSession = on }
    }

    // MARK: Expozice

    /// Plně automatická expozice s korekcí.
    func setAutoExposure(bias: Float) throws {
        guard let device else { return }
        try withLock(device) {
            if device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposureMode = .continuousAutoExposure
            }
            let value = min(max(bias, device.minExposureTargetBias), device.maxExposureTargetBias)
            device.setExposureTargetBias(value, completionHandler: nil)
        }
    }

    func setManualExposure(seconds: Double, iso: Float, bias: Float) throws {
        guard let device, device.isExposureModeSupported(.custom) else { return }
        let format = device.activeFormat
        let longest = min(format.maxExposureDuration.seconds, device.activeVideoMaxFrameDuration.seconds)
        let shortest = format.minExposureDuration.seconds
        let duration = CMTime(seconds: min(max(seconds, shortest), longest), preferredTimescale: 1_000_000)
        let value = min(max(iso, format.minISO), format.maxISO)
        try withLock(device) {
            device.setExposureModeCustom(duration: duration, iso: value, completionHandler: nil)
            // V ručním režimu korekce nemění obraz, jen cíl, podle kterého se dorovnává ISO.
            let target = min(max(bias, device.minExposureTargetBias), device.maxExposureTargetBias)
            device.setExposureTargetBias(target, completionHandler: nil)
        }
    }

    func lockExposure() throws {
        guard let device, device.exposureMode != .custom else { return }
        try withLock(device) {
            if device.isExposureModeSupported(.locked) { device.exposureMode = .locked }
        }
    }

    // MARK: Bílá

    func setWhite(_ white: WhiteBalance) throws {
        guard let device else { return }
        try withLock(device) {
            switch white {
            case .auto:
                if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                    device.whiteBalanceMode = .continuousAutoWhiteBalance
                }
            case .locked:
                if device.isWhiteBalanceModeSupported(.locked) { device.whiteBalanceMode = .locked }
            case .manual(let kelvin, let tint):
                guard device.isLockingWhiteBalanceWithCustomDeviceGainsSupported else { return }
                var gains = device.deviceWhiteBalanceGains(
                    for: .init(temperature: Float(kelvin), tint: Float(tint)))
                let top = device.maxWhiteBalanceGain
                gains.redGain = min(max(gains.redGain, 1), top)
                gains.greenGain = min(max(gains.greenGain, 1), top)
                gains.blueGain = min(max(gains.blueGain, 1), top)
                device.setWhiteBalanceModeLocked(with: gains, completionHandler: nil)
            }
        }
    }

    // MARK: Ostření

    func setFocus(_ focus: Focus) throws {
        stopPull()
        guard let device else { return }
        try withLock(device) {
            switch focus {
            case .auto:
                if device.isFocusPointOfInterestSupported {
                    device.focusPointOfInterest = CGPoint(x: 0.5, y: 0.5)
                }
                if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
            case .locked:
                if device.isFocusModeSupported(.locked) { device.focusMode = .locked }
            case .manual(let position):
                guard device.isLockingFocusWithCustomLensPositionSupported else { return }
                device.setFocusModeLocked(lensPosition: min(max(position, 0), 1), completionHandler: nil)
            }
        }
    }

    /// Zaostří na bod a zůstane tam. `exposure` přesune na stejné místo i měření expozice.
    func focus(at point: CGPoint, exposure: Bool) throws {
        stopPull()
        guard let device else { return }
        try withLock(device) {
            if device.isFocusPointOfInterestSupported, device.isFocusModeSupported(.autoFocus) {
                device.focusPointOfInterest = point
                device.focusMode = .autoFocus
            }
            if exposure, device.isExposurePointOfInterestSupported,
               device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposurePointOfInterest = point
                device.exposureMode = .continuousAutoExposure
            }
        }
    }

    /// Plynule přejede z místa, kde objektiv právě je. Každý další povel k ostření přejezd ukončí;
    /// `done` se pak nezavolá.
    func pullFocus(to target: Float, duration: Double, easing: FocusEasing = .smooth, done: @escaping (Error?) -> Void) {
        stopPull()
        guard let device, device.isLockingFocusWithCustomLensPositionSupported else {
            done(nil)
            return
        }
        let from = device.lensPosition
        let end = min(max(target, 0), 1)
        pull = FocusPull(duration: duration, easing: easing, queue: queue) { [weak self] part in
            guard let self else { return }
            let position = part >= 1 ? end : from + (end - from) * Float(part)
            do {
                try self.withLock(device) {
                    device.setFocusModeLocked(lensPosition: min(max(position, 0), 1), completionHandler: nil)
                }
            } catch {
                self.stopPull()
                done(error)
                return
            }
            if part >= 1 {
                self.stopPull()
                done(nil)
            }
        }
    }

    func stopPull() {
        pull?.stop()
        pull = nil
    }

    // MARK: Pomůcky

    private func withLock(_ device: AVCaptureDevice, _ action: () -> Void) throws {
        try device.lockForConfiguration()
        defer { device.unlockForConfiguration() }
        try ObjCTry.run(action)
    }

    /// Změna nastavení session. Potvrdí se i tehdy, když uvnitř nastane výjimka.
    private func changeSession(_ action: () -> Void) throws {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        try ObjCTry.run(action)
    }

    static func code(_ type: OSType) -> String {
        let shifts: [UInt32] = [24, 16, 8, 0]
        return String(decoding: shifts.map { UInt8((type >> $0) & 0xff) }, as: UTF8.self)
    }

    /// Popis kamery do diagnostiky.
    var description: [String] {
        let formats = streamer.photoOutput.availableRawPhotoPixelFormatTypes.map { Self.code($0) }
        var lines = ["RAW formáty: " + formats.joined(separator: ", ")]
        if let device {
            let size = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
            let top = device.activeFormat.videoSupportedFrameRateRanges.map { $0.maxFrameRate }.max() ?? 0
            lines.append("Formát kamery: \(size.width)x\(size.height), max \(Int(top)) fps")
        }
        let zsl = streamer.photoOutput.isZeroShutterLagSupported ? "ano" : "ne"
        let responsive = streamer.photoOutput.isResponsiveCaptureSupported ? "ano" : "ne"
        lines.append("Zero shutter lag: \(zsl), responsive: \(responsive), zvuk: \(hasAudio ? "ano" : "ne")")
        return lines
    }
}
