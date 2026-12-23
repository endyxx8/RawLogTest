import CoreML
import CoreVideo
import Metal
import Vision

/// Síť v aplikaci: rozměr, vstupy sdílené s GPU a výstup.
final class LensNet {
    let width: Int
    let height: Int
    private let model: MLModel
    private let inputs: [String: MTLBuffer]
    private let output: String

    /// `inputs`: název vstupu a počet kanálů.
    init(_ name: String, width: Int, height: Int, inputs: [String: Int], output: String, device: MTLDevice) throws {
        guard let url = Bundle.main.url(forResource: name, withExtension: "mlmodelc") else {
            throw SimpleError("V aplikaci chybí model \(name)")
        }
        let configuration = MLModelConfiguration()
        #if targetEnvironment(simulator)
        configuration.computeUnits = .cpuOnly
        #else
        configuration.computeUnits = .all
        #endif
        model = try MLModel(contentsOf: url, configuration: configuration)
        var buffers: [String: MTLBuffer] = [:]
        for (name, channels) in inputs {
            guard let buffer = device.makeBuffer(length: width * height * channels * 2, options: .storageModeShared) else {
                throw SimpleError("Málo paměti GPU")
            }
            buffers[name] = buffer
        }
        self.inputs = buffers
        self.width = width
        self.height = height
        self.output = output
    }

    subscript(name: String) -> MTLBuffer { inputs[name]! }

    /// Spočítá síť nad tím, co GPU zapsala do vstupů. Výstup má jeden kanál.
    func run() throws -> [Float16] {
        var features: [String: MLFeatureValue] = [:]
        for (name, buffer) in inputs {
            let channels = buffer.length / (width * height * 2)
            let array = try MLMultiArray(
                dataPointer: buffer.contents(), shape: [1, channels, height, width].map { NSNumber(value: $0) },
                dataType: .float16,
                strides: [channels * width * height, width * height, width, 1].map { NSNumber(value: $0) }, deallocator: nil)
            features[name] = MLFeatureValue(multiArray: array)
        }
        let result = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: features))
        guard let array = result.featureValue(for: output)?.multiArrayValue else { throw SimpleError("Síť nic nevrátila") }
        return try values(array)
    }

    /// Řádky výstupu můžou být v paměti s mezerami, proto se čtou podle kroků.
    private func values(_ array: MLMultiArray) throws -> [Float16] {
        let shape = array.shape.map(\.intValue), strides = array.strides.map(\.intValue)
        guard shape.count >= 2, shape[shape.count - 1] == width, shape[shape.count - 2] == height else {
            throw SimpleError("Síť vrátila jiný rozměr")
        }
        let across = strides[strides.count - 1], down = strides[strides.count - 2]
        var out = [Float16](repeating: 0, count: width * height)
        if array.dataType == .float16 {
            let p = array.dataPointer.assumingMemoryBound(to: Float16.self)
            for y in 0..<height { for x in 0..<width { out[y * width + x] = p[y * down + x * across] } }
        } else if array.dataType == .float32 {
            let p = array.dataPointer.assumingMemoryBound(to: Float.self)
            for y in 0..<height { for x in 0..<width { out[y * width + x] = Float16(p[y * down + x * across]) } }
        } else {
            throw SimpleError("Síť vrátila neznámý formát")
        }
        return out
    }
}

/// Malý šedý obrázek pro hledání obličejů a pohybu.
enum LensEye {
    /// Z prvních tří kanálů vstupu sítě udělá šedý obraz ve správném poměru stran.
    static func gray(_ buffer: MTLBuffer, netWidth: Int, netHeight: Int, width: Int, height: Int) -> CVPixelBuffer? {
        var made: CVPixelBuffer?
        let options = [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()] as CFDictionary
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_OneComponent8, options, &made)
        guard let made else { return nil }
        CVPixelBufferLockBaseAddress(made, [])
        defer { CVPixelBufferUnlockBaseAddress(made, []) }
        guard let base = CVPixelBufferGetBaseAddress(made) else { return nil }
        let row = CVPixelBufferGetBytesPerRow(made), area = netWidth * netHeight
        let p = buffer.contents().assumingMemoryBound(to: Float16.self)
        for y in 0..<height {
            let line = (base + y * row).assumingMemoryBound(to: UInt8.self)
            let from = min((2 * y + 1) * netHeight / (2 * height), netHeight - 1)
            for x in 0..<width {
                let i = from * netWidth + min((2 * x + 1) * netWidth / (2 * width), netWidth - 1)
                let v = 0.2126 * Float(p[i]) + 0.7152 * Float(p[i + area]) + 0.0722 * Float(p[i + 2 * area])
                line[x] = UInt8(min(max(v, 0), 1) * 255)
            }
        }
        return made
    }

    /// Prázdný šedý obraz, do kterého umí psát grafika.
    static func empty(width: Int, height: Int) -> CVPixelBuffer? {
        var made: CVPixelBuffer?
        let options = [kCVPixelBufferIOSurfacePropertiesKey: [String: Any](), kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_OneComponent8, options, &made)
        return made
    }

    /// Body šedého obrazu po řádcích.
    static func bytes(_ image: CVPixelBuffer) -> [UInt8] {
        CVPixelBufferLockBaseAddress(image, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        let w = CVPixelBufferGetWidth(image), h = CVPixelBufferGetHeight(image), row = CVPixelBufferGetBytesPerRow(image)
        var result = [UInt8](repeating: 0, count: w * h)
        guard let base = CVPixelBufferGetBaseAddress(image) else { return result }
        result.withUnsafeMutableBytes { target in
            for y in 0..<h { memcpy(target.baseAddress! + y * w, base + y * row, w) }
        }
        return result
    }

    /// Obličeje v souřadnicích 0–1 s počátkem vlevo nahoře.
    static func faces(_ image: CVPixelBuffer) -> [CGRect] {
        let request = VNDetectFaceRectanglesRequest()
        #if targetEnvironment(simulator)
        request.usesCPUOnly = true
        #endif
        try? VNImageRequestHandler(cvPixelBuffer: image).perform([request])
        return (request.results ?? []).map { face in
            let box = face.boundingBox
            return CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
        }
    }

    /// Odkud se každý bod oproti minulému snímku posunul, v podílu rozměru obrazu. nil = nejde určit.
    static func flow(from old: CVPixelBuffer, to new: CVPixelBuffer) -> (x: [Float], y: [Float])? {
        if let made = systemFlow(from: old, to: new) { return made }
        // Systémový výpočet umí selhat, například v simulátoru. Vlastní běží všude.
        let w = CVPixelBufferGetWidth(new), h = CVPixelBufferGetHeight(new)
        guard CVPixelBufferGetWidth(old) == w, CVPixelBufferGetHeight(old) == h else { return nil }
        return FlowMath.flow(now: bytes(new), old: bytes(old), width: w, height: h)
    }

    private static func systemFlow(from old: CVPixelBuffer, to new: CVPixelBuffer) -> (x: [Float], y: [Float])? {
        let request = VNGenerateOpticalFlowRequest(targetedCVPixelBuffer: old)
        request.computationAccuracy = .medium
        request.outputPixelFormat = kCVPixelFormatType_TwoComponent32Float
        do { try VNImageRequestHandler(cvPixelBuffer: new).perform([request]) } catch { return nil }
        guard let result = request.results?.first?.pixelBuffer else { return nil }
        let w = CVPixelBufferGetWidth(new), h = CVPixelBufferGetHeight(new)
        guard CVPixelBufferGetWidth(result) == w, CVPixelBufferGetHeight(result) == h else { return nil }
        for buffer in [result, old, new] { CVPixelBufferLockBaseAddress(buffer, .readOnly) }
        defer { for buffer in [result, old, new] { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) } }
        guard let base = CVPixelBufferGetBaseAddress(result), let a = CVPixelBufferGetBaseAddress(old),
              let b = CVPixelBufferGetBaseAddress(new) else { return nil }
        let row = CVPixelBufferGetBytesPerRow(result), rowA = CVPixelBufferGetBytesPerRow(old)
        let rowB = CVPixelBufferGetBytesPerRow(new)
        var x = [Float](repeating: 0, count: w * h), y = x
        for j in 0..<h {
            let line = (base + j * row).assumingMemoryBound(to: Float.self)
            for i in 0..<w {
                x[j * w + i] = line[2 * i]
                y[j * w + i] = line[2 * i + 1]
            }
        }
        // Systém nepopisuje směr šipek jednoznačně. Vyzkouší se oba a vezme se ten, se kterým obrazy sedí.
        func error(_ sign: Float) -> Float {
            var sum: Float = 0
            for j in stride(from: 4, to: h - 4, by: 9) {
                for i in stride(from: 4, to: w - 4, by: 9) {
                    let k = j * w + i
                    let u = min(max(Int((Float(i) + sign * x[k]).rounded()), 0), w - 1)
                    let v = min(max(Int((Float(j) + sign * y[k]).rounded()), 0), h - 1)
                    let p = (a + v * rowA).load(fromByteOffset: u, as: UInt8.self)
                    let q = (b + j * rowB).load(fromByteOffset: i, as: UInt8.self)
                    sum += min(abs(Float(p) - Float(q)), 40)
                }
            }
            return sum
        }
        let still = error(0), plus = error(1), minus = error(-1)
        guard min(plus, minus) < still else {
            return ([Float](repeating: 0, count: w * h), [Float](repeating: 0, count: w * h))
        }
        let sign: Float = plus <= minus ? 1 : -1
        for k in 0..<w * h {
            x[k] *= sign / Float(w)
            y[k] *= sign / Float(h)
        }
        return (x, y)
    }
}
