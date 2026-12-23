import AVFoundation
import SwiftUI
import UIKit

/// Údaje o kameře u jednoho klipu, v okně z galerie.
struct CameraFactsSheet: View {
    let name: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            CameraFactsView(name: name)
                .toolbar { Button("Hotovo") { dismiss() } }
        }
    }
}

struct CameraFactsView: View {
    let name: String
    @ObservedObject var notes = ClipNotes.shared
    /// Klipy ze starších verzí údaje uložené nemají, aspoň něco se přečte ze souboru.
    @State private var fromFile: [CameraFacts.Row] = []

    var body: some View {
        let note = notes[name]
        let rows = note.camera?.rows ?? fromFile
        return List {
            Section("Klip") {
                LabeledContent("Soubor", value: name)
                if let slate = note.slateText { LabeledContent("Klapka", value: slate) }
                if let text = shotLine(note) { LabeledContent("Záběr", value: text) }
            }
            Section {
                ForEach(rows) { row in LabeledContent(row.title, value: row.value) }
            } header: {
                Text("Kamera")
            } footer: {
                Text(footer(note, empty: rows.isEmpty))
            }
        }
        .navigationTitle("Údaje o kameře")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: name) {
            if notes[name].camera == nil { fromFile = await Self.read(name) }
        }
    }

    private func shotLine(_ note: ClipNote) -> String? {
        let parts = [note.shotSize, note.shotText].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    private func footer(_ note: ClipNote, empty: Bool) -> String {
        if empty { return "O tomhle klipu nic dalšího nevíme." }
        if note.camera == nil { return "Klip vznikl ve starší verzi, údaje jsou přečtené ze souboru." }
        return "Bílá z automatiky je teplota světla, jak ji odhadla kamera. Rozsah znamená, že se hodnota za záznamu měnila."
    }

    private static func read(_ name: String) async -> [CameraFacts.Row] {
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent(name)
        let asset = AVURLAsset(url: url)
        var rows: [CameraFacts.Row] = []
        if let info = await ClipInfo.read(asset) {
            rows.append(CameraFacts.Row(title: "Log", value: info.curve))
            rows.append(CameraFacts.Row(title: "Kodek", value: info.codec))
            rows.append(CameraFacts.Row(title: "Rozměr obrazu", value: info.size))
        }
        if let track = try? await asset.loadTracks(withMediaType: .video).first,
           let fps = try? await track.load(.nominalFrameRate), fps > 0 {
            rows.append(CameraFacts.Row(title: "Snímky za sekundu", value: String(format: "%.3f", fps)))
        }
        if let timecode = await TimecodeTrack.read(url) {
            rows.append(CameraFacts.Row(title: "Začátek (časový kód)", value: timecode))
        }
        return rows
    }
}

extension ClipNotes {
    /// Klipy pro zprávu od kamery. `project` = jen klipy jednoho projektu.
    func reportClips(project: String?) -> [ReportClip] {
        all.compactMap { entry -> ReportClip? in
            let name = entry.key, note = entry.value
            if let project, note.project != project { return nil }
            return ReportClip(name: name, project: note.project, scene: note.scene, shot: note.shot, take: note.take,
                              good: note.rating == .good, bad: note.rating == .bad, note: note.note,
                              shotText: note.shotText, shotSize: note.shotSize, facts: note.camera)
        }
    }
}

/// Zpráva od kamery jako text a PDF ke sdílení.
struct CameraReportSheet: View {
    /// nil = všechny klipy.
    let project: String?
    @Environment(\.dismiss) private var dismiss
    @State private var preview = ""
    @State private var pdf: URL?
    @State private var text: URL?

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(preview)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            .navigationTitle("Zpráva od kamery")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .task { build() }
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) { Button("Hotovo") { dismiss() } }
        ToolbarItem(placement: .topBarTrailing) {
            if let pdf { ShareLink(item: pdf) { Label("Sdílet PDF", systemImage: "doc.richtext") } }
        }
        ToolbarItem(placement: .topBarTrailing) {
            if let text { ShareLink(item: text) { Label("Sdílet text", systemImage: "doc.plaintext") } }
        }
    }

    private func build() {
        let clips = ClipNotes.shared.reportClips(project: project)
        let lines = CameraReport.lines(clips, title: project ?? "všechny klipy", date: Date())
        let words = CameraReport.text(lines)
        preview = words
        let folder = FileManager.default.temporaryDirectory
        let textFile = folder.appendingPathComponent("RawLog-zprava-od-kamery.txt")
        let pdfFile = folder.appendingPathComponent("RawLog-zprava-od-kamery.pdf")
        if (try? words.write(to: textFile, atomically: true, encoding: .utf8)) != nil { text = textFile }
        if (try? ReportPDF.make(lines).write(to: pdfFile, options: .atomic)) != nil { pdf = pdfFile }
    }
}

/// PDF na stránky A4, písmo podle druhu řádku.
enum ReportPDF {
    static func make(_ lines: [CameraReport.Line]) -> Data {
        let page = CGRect(x: 0, y: 0, width: 595, height: 842)
        let margin: CGFloat = 40
        let options: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        return UIGraphicsPDFRenderer(bounds: page).pdfData { context in
            context.beginPage()
            var y = margin
            for line in lines {
                let attributes = style(line.kind)
                let indent = indent(line.kind)
                let width = page.width - 2 * margin - indent
                let text = line.text as NSString
                let box = text.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                            options: options, attributes: attributes, context: nil)
                let height = ceil(box.height)
                let gap = y > margin ? space(line.kind) : 0
                if y + gap + height > page.height - margin {
                    context.beginPage()
                    y = margin
                } else {
                    y += gap
                }
                text.draw(with: CGRect(x: margin + indent, y: y, width: width, height: height),
                          options: options, attributes: attributes, context: nil)
                y += height
            }
        }
    }

    private static func style(_ kind: CameraReport.Kind) -> [NSAttributedString.Key: Any] {
        let font: UIFont
        switch kind {
        case .title: font = UIFont.boldSystemFont(ofSize: 18)
        case .info: font = UIFont.systemFont(ofSize: 10)
        case .project: font = UIFont.boldSystemFont(ofSize: 14)
        case .scene: font = UIFont.boldSystemFont(ofSize: 12)
        case .shot: font = UIFont.systemFont(ofSize: 11, weight: .semibold)
        case .take: font = UIFont.systemFont(ofSize: 10, weight: .medium)
        case .detail: font = UIFont.systemFont(ofSize: 9)
        }
        let grey = kind == .info || kind == .detail
        return [.font: font, .foregroundColor: grey ? UIColor.darkGray : UIColor.black]
    }

    private static func indent(_ kind: CameraReport.Kind) -> CGFloat {
        switch kind {
        case .title, .info, .project: return 0
        case .scene: return 8
        case .shot: return 16
        case .take: return 24
        case .detail: return 32
        }
    }

    private static func space(_ kind: CameraReport.Kind) -> CGFloat {
        switch kind {
        case .project: return 16
        case .scene: return 10
        case .shot, .take: return 6
        case .title, .info, .detail: return 2
        }
    }
}
