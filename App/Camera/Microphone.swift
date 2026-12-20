import AVFoundation
import Combine

/// Vybraný vstup zvuku, jak se ukládá do nastavení.
struct MicChoice: Codable, Equatable {
    var uid: String
    var port: String
    var name: String
    /// Jen u vestavěného mikrofonu: který z nich, nil = nechat na iOS.
    var source: Int?

    /// Po odpojení a připojení může mít stejný mikrofon jiné uid, pak rozhodne druh a název.
    func find(in inputs: [AVAudioSessionPortDescription]) -> AVAudioSessionPortDescription? {
        inputs.first { $0.uid == uid } ?? inputs.first { $0.portType.rawValue == port && $0.portName == name }
    }
}

/// Co si uživatel přeje. Kopie z nastavení pro frontu kamery.
struct MicWish {
    let choice: MicChoice?
    let bluetooth: Bool
    let gains: [String: Float]

    init(_ settings: CameraSettings) {
        choice = settings.mic
        bluetooth = settings.micBluetooth
        gains = settings.micGains
    }

    /// Bez přání vybírá vstup iOS stejně jako ve starších verzích.
    var isEmpty: Bool { choice == nil && !bluetooth }
}

struct MicOption: Identifiable, Equatable {
    let choice: MicChoice
    let title: String
    let detail: String

    var id: String { "\(choice.uid)#\(choice.source ?? -1)" }
}

/// Výběr mikrofonu a hlasitosti nahrávání. Kromě `state` se všechno volá jen z fronty kamery.
final class Microphone: ObservableObject {
    struct State: Equatable {
        var options: [MicOption] = []
        /// Vstup, který teď opravdu nahrává.
        var uid = ""
        var name = ""
        var canSetGain = false
        var gain: Float = 0
    }

    /// Mění se jen na hlavním vlákně.
    @Published private(set) var state = State()

    private let session = AVAudioSession.sharedInstance()
    /// Vstup řídí aplikace. Dokud si uživatel nevybere, nechává se všechno na iOS.
    private var managed = false

    /// Použije výběr. Vrátí zprávu, když to nejde. Za běhu záznamu se volat nesmí.
    func apply(_ wish: MicWish, hardware: CameraHardware) -> String? {
        var problem: String?
        do {
            if !wish.isEmpty {
                managed = true
                try hardware.setAutomaticAudio(false)
                try setCategory(bluetooth: wish.bluetooth)
                try session.setActive(true)
                try choose(wish.choice)
            } else if managed {
                try setCategory(bluetooth: false)
                try session.setPreferredInput(nil)
                try hardware.setAutomaticAudio(true)
                managed = false
            }
        } catch {
            problem = "Mikrofon nejde přepnout: \(error.localizedDescription)"
        }
        refresh(wish)
        return problem
    }

    private func setCategory(bluetooth: Bool) throws {
        // Bez těchto voleb by se přehrávání v galerii ozvalo jen ze sluchátka u ucha.
        var options: AVAudioSession.CategoryOptions = [.defaultToSpeaker, .allowBluetoothA2DP]
        if bluetooth { options.insert(.allowBluetooth) }
        guard session.category != .playAndRecord || session.mode != .videoRecording
            || session.categoryOptions != options else { return }
        try session.setCategory(.playAndRecord, mode: .videoRecording, options: options)
    }

    private func choose(_ choice: MicChoice?) throws {
        guard let choice else { return try session.setPreferredInput(nil) }
        let inputs = session.availableInputs ?? []
        guard let port = choice.find(in: inputs) else {
            // Vybraný mikrofon chybí. Vestavěný se nastaví napevno, aby se vstup
            // po připojení nezměnil sám od sebe uprostřed záznamu.
            return try session.setPreferredInput(inputs.first { $0.portType == .builtInMic })
        }
        try session.setPreferredInput(port)
        if port.portType == .builtInMic {
            let source = port.dataSources?.first { $0.dataSourceID.intValue == choice.source }
            try port.setPreferredDataSource(source)
        }
    }

    /// Při záznamu: co nahrává teď, to nahrává až do konce, i když se odpojený mikrofon vrátí.
    func hold() {
        guard managed, let input = session.currentRoute.inputs.first else { return }
        try? session.setPreferredInput(input)
    }

    /// Nastaví uloženou hlasitost a přečte, co je k dispozici.
    func refresh(_ wish: MicWish) {
        let input = session.currentRoute.inputs.first
        if let input, let gain = wish.gains[input.uid], session.isInputGainSettable,
           abs(session.inputGain - gain) > 0.005 {
            try? session.setInputGain(min(max(gain, 0), 1))
        }
        var next = State()
        next.options = (session.availableInputs ?? []).flatMap { Self.options($0) }
        next.uid = input?.uid ?? ""
        next.name = input.map { Self.title($0) } ?? ""
        next.canSetGain = input != nil && session.isInputGainSettable
        next.gain = session.inputGain
        let final = next
        DispatchQueue.main.async { if self.state != final { self.state = final } }
    }

    /// Název vstupu, který teď nahrává.
    static var currentName: String {
        AVAudioSession.sharedInstance().currentRoute.inputs.first.map { title($0) } ?? "žádný mikrofon"
    }

    // MARK: Popisky

    private static func options(_ port: AVAudioSessionPortDescription) -> [MicOption] {
        func option(_ source: AVAudioSessionDataSourceDescription?) -> MicOption {
            let choice = MicChoice(uid: port.uid, port: port.portType.rawValue, name: port.portName,
                                   source: source?.dataSourceID.intValue)
            return MicOption(choice: choice, title: title(port), detail: source.map { place($0) } ?? kind(port.portType))
        }
        var result = [option(nil)]
        if port.portType == .builtInMic, let sources = port.dataSources, sources.count > 1 {
            result += sources.map { option($0) }
        }
        return result
    }

    private static func title(_ port: AVAudioSessionPortDescription) -> String {
        port.portType == .builtInMic ? "iPhone" : port.portName
    }

    private static func kind(_ type: AVAudioSession.Port) -> String {
        if type == .builtInMic { return "Vestavěný" }
        if type == .usbAudio { return "USB" }
        if type == .headsetMic { return "Sluchátka s mikrofonem" }
        if type == .bluetoothHFP || type == .bluetoothLE { return "Bluetooth" }
        if type == .lineIn { return "Linkový vstup" }
        return "Externí"
    }

    private static func place(_ source: AVAudioSessionDataSourceDescription) -> String {
        guard let side = source.orientation else { return source.dataSourceName }
        if side == .back { return "Zadní, od kamery" }
        if side == .front { return "Přední, k tobě" }
        if side == .bottom { return "Spodní" }
        if side == .top { return "Horní" }
        return source.dataSourceName
    }
}
