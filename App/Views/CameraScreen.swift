import SwiftUI

@main
struct RawLogApp: App {
    var body: some Scene {
        WindowGroup {
            CameraScreen()
                .preferredColorScheme(.dark)
                .tint(.accent)
        }
    }
}

extension Color {
    static let accent = Color(red: 1, green: 0.74, blue: 0.25)
    static let tile = Color(white: 0.13)
}

/// Která lišta je otevřená nad spodním okrajem obrazu.
enum Panel: Equatable {
    case shutter, iso, white, focus, guide, view, presets, slate, ghost, lens
}

struct CameraScreen: View {
    @StateObject private var engine = CameraEngine()
    @StateObject private var ghost = Ghost()
    @State private var panel: Panel?
    /// Čistý režim: zůstane jen obraz, výřez s mřížkou, záznam a časový kód.
    @State private var clean = false
    @State private var showSettings = false
    @State private var showLibrary = false
    @State private var showShots = false
    @State private var focusPoint: CGPoint?
    @State private var focusID = 0

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width > geo.size.height
            let layout = wide ? AnyLayout(HStackLayout(spacing: 14)) : AnyLayout(VStackLayout(spacing: 10))
            layout {
                // Obraz je vždycky druhý. Mění se jen okolí, takže se náhled nikdy nezakládá znovu.
                leadingControls(wide: wide)
                VStack(spacing: 6) {
                    if wide && !clean { statusBar }
                    picture
                }
                trailingControls(wide: wide)
            }
            .padding(wide ? .vertical : .horizontal, clean ? 0 : 8)
        }
        // Klávesnice u názvu předvolby nesmí zmáčknout obraz a ovládání.
        .ignoresSafeArea(.keyboard)
        .background(Color.black.ignoresSafeArea())
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .defersSystemGestures(on: .all)
        .alert("Zachráněný klip", isPresented: Binding(
            get: { engine.rescued != nil && !showLibrary && !showSettings && !showShots },
            set: { if !$0 { engine.rescued = nil } })) {
            Button("Otevřít galerii") {
                engine.rescued = nil
                showLibrary = true
            }
            Button("OK", role: .cancel) {}
        } message: {
            Text(engine.rescued ?? "")
        }
        .sheet(isPresented: $showSettings) { SettingsView(engine: engine) }
        .sheet(isPresented: $showLibrary) { LibraryView(engine: engine) }
        .sheet(isPresented: $showShots) { ProjectsView(engine: engine) }
        .onChange(of: engine.isRecording) { _, recording in
            if recording { closePanel() }
        }
        .onChange(of: showLibrary) { _, open in engine.rest(open) }
        .onAppear {
            engine.start()
            #if targetEnvironment(simulator)
            let name = DemoScript.name ?? ""
            if name.hasSuffix("settings") || name.hasSuffix("calibration") { showSettings = true }
            if ["library", "player", "exportsheet"].contains(where: { name.hasSuffix($0) }) { showLibrary = true }
            if name.hasSuffix("guide") { panel = .guide }
            if name.hasSuffix("iso") { panel = .iso }
            if name.hasSuffix("presets") { panel = .presets }
            if name.hasSuffix("look") { panel = .view }
            if name.hasSuffix("ghost") {
                ghost.on = true
                panel = .ghost
            }
            if name.hasSuffix("clean") { clean = true }
            if name.hasSuffix("shotlist") { DispatchQueue.main.asyncAfter(deadline: .now() + 3) { showShots = true } }
            if name.hasSuffix("greycard") { panel = .white }
            if name.hasSuffix("focus") {
                engine.setFocus(.manual(0.2))
                engine.saveFocus(.a)
                engine.setFocus(.manual(0.8))
                engine.saveFocus(.b)
                engine.setFocus(.manual(0.5))
                engine.saveFocus(.c)
                engine.setFocusStyle(FocusStyle(name: "Okno", seconds: 4, easing: .fastEnd), for: .c)
                panel = .focus
            }
            #endif
        }
    }

    @ViewBuilder private func leadingControls(wide: Bool) -> some View {
        if !clean {
            if wide { leftColumn } else { tallStatusBar }
        }
    }

    @ViewBuilder private func trailingControls(wide: Bool) -> some View {
        if clean {
            if wide { cleanColumn } else { cleanRow }
        } else {
            if wide { rightColumn } else { bottomControls }
        }
    }

    // MARK: Obraz

    private var landscapeFrame: (width: Int, height: Int) {
        engine.settings.frame.dimensions(rawWidth: engine.rawSize.width, rawHeight: engine.rawSize.height)
    }

    private var picture: some View {
        GeometryReader { geo in
            let size = landscapeFrame
            let upright = geo.size.height > geo.size.width
            // S nasazeným anamorfotem se náhled roztáhne do šířky senzoru, pixely klipu zůstanou stejné.
            let squeeze = engine.settings.squeeze
            let ratio = squeeze.shownRatio(width: size.width, height: size.height, upright: upright)
            let width = min(geo.size.width, geo.size.height * ratio)
            let height = width / ratio
            let widescreen = engine.settings.lens.isWide && width > height
            let showsCamera = engine.settings.monitor == .camera && !engine.isRecording
            let covered = Double(size.width * engine.settings.frame.scale) / Double(engine.rawSize.width)

            // Klepnutí vedle obrazu zavře lištu stejně jako klepnutí do něj.
            Color.clear.contentShape(Rectangle()).onTapGesture { closePanel() }
            ZStack {
                PreviewSurface(engine: engine, showsCamera: showsCamera, overscan: 1 / covered,
                               squeeze: CGFloat(squeeze.factor))
                    .onTapGesture(coordinateSpace: .local) { point in tapFocus(point, width: width, height: height) }
                    .modifier(SpotMeterGesture(spot: engine.spot, enabled: panel == nil && !showsCamera,
                                               width: width, height: height, quarterTurns: engine.quarterTurns,
                                               loupe: engine.loupe))
                Group {
                    // Zůstává i v čistém režimu, stejně jako mřížka a výřez.
                    if ghost.on { GhostOverlay(engine: engine, ghost: ghost, width: width, height: height) }
                    if !engine.loupe {
                        BoardOverlay(shotID: engine.settings.slate.on ? engine.settings.slate.shotID : nil,
                                     width: width, height: height)
                    }
                    if engine.settings.guide {
                        GuideOverlay(aspect: engine.settings.guideAspect, dim: engine.settings.guideDim,
                                     line: engine.settings.guideLine)
                    } else if widescreen {
                        GuideOverlay(aspect: .scope, dim: 1, line: false)
                    }
                    if engine.settings.grid || engine.settings.centerCross {
                        // Se zapnutým výřezem se komponuje podle něj, ne podle celého snímku.
                        let cut = engine.settings.guide
                            ? engine.settings.guideAspect.fit(width: width, height: height)
                            : widescreen ? GuideAspect.scope.fit(width: width, height: height) : (width, height)
                        GridOverlay(style: engine.settings.grid ? engine.settings.gridStyle : nil,
                                    cross: engine.settings.centerCross)
                            .frame(width: cut.0, height: cut.1)
                    }
                    if engine.settings.level && !clean { LevelOverlay() }
                    if panel == .white && !engine.loupe && !showsCamera {
                        GreyCardFrame(raw: engine.rawSize, shown: size, scale: engine.settings.frame.scale,
                                      width: width, upright: upright, squeeze: squeeze.factor)
                    }
                    if let focusPoint {
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(Color.accent, lineWidth: 1.5)
                            .frame(width: 64, height: 64)
                            .position(focusPoint)
                    }
                }
                .allowsHitTesting(false)
                if engine.isRecording {
                    Rectangle().strokeBorder(Color.red, lineWidth: 2).allowsHitTesting(false)
                }
            }
            .frame(width: width, height: height)
            .overlay(alignment: .topLeading) { badges.padding(8) }
            .overlay(alignment: .topTrailing) {
                if let scope = engine.settings.scope, !showsCamera && !clean {
                    ScopeView(kind: scope, histogram: engine.histogram, clipCode: engine.clipCode,
                              scopes: engine.scopes) { engine.settings.scope = scope.next }
                        .padding(8)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if !clean && panel == nil {
                    VStack(alignment: .leading, spacing: 8) {
                        ActiveShotStrip(engine: engine) { showShots = true }
                        cornerButtons(tall: upright)
                    }
                    .padding(8)
                }
            }
            .overlay(alignment: .trailing) {
                if engine.settings.falseColor && !clean && !showsCamera {
                    ExposureLegend(zones: engine.settings.zones).padding(8)
                }
            }
            .position(x: geo.size.width / 2, y: geo.size.height / 2)
            .overlay(alignment: .bottom) { openPanel }
            .overlay { phaseCover }
        }
    }

    /// Na výšku by se klapka vedle filmu nevešla, je proto nad ním.
    @ViewBuilder private func cornerButtons(tall: Bool) -> some View {
        if tall {
            VStack(alignment: .leading, spacing: 8) {
                slateButton
                HStack(spacing: 8) { filmButton; lensButton; ghostButton; sequenceButton }
            }
        } else {
            HStack(spacing: 8) { filmButton; lensButton; ghostButton; sequenceButton; slateButton }
        }
    }

    /// Krok sekvence značek ostření i se zavřenou lištou, třeba při natáčení.
    @ViewBuilder private var sequenceButton: some View {
        if engine.sequenceMarks.count >= 2 && engine.canSetLens { SequenceOverlayButton(engine: engine) }
    }

    /// Při záznamu ukazuje, co se točí, přepsat jde až potom.
    private var slateButton: some View {
        SlateButton(slate: engine.settings.slate) { open(.slate) }.disabled(engine.isRecording)
    }

    private var ghostButton: some View {
        ToolButton("Návaznost", icon: "square.on.square.dashed", on: ghost.on, hold: {
            ghost.on = true
            open(.ghost)
        }) {
            ghost.on.toggle()
            if ghost.on { open(.ghost) }
        }
        .fixedSize()
    }

    private var badges: some View {
        VStack(alignment: .leading, spacing: 4) {
            // V čistém režimu zůstávají jen varování, kvůli kterým může klip dopadnout špatně.
            if clean { spaceWarning } else { infoBadges }
            if engine.missingFrames > 0, engine.isRecording {
                Badge("Vynechané snímky: \(engine.missingFrames)", color: .red)
            }
            if engine.thermal == .serious || engine.thermal == .critical {
                Badge("Telefon se přehřívá", color: .red)
            }
            if engine.audioClipped, engine.settings.recordAudio { Badge("Zvuk je přebuzený", color: .red) }
            if let message = engine.message { Badge(message) }
        }
        .allowsHitTesting(false)
        .animation(.default, value: engine.message)
    }

    @ViewBuilder private var infoBadges: some View {
        if engine.settings.guide { Badge(guideText) }
        if engine.loupe { Badge("Lupa 3×", color: .accent) }
        if engine.settings.falseColor { Badge(engine.settings.zones ? "EV zóny" : "False color", color: .accent) }
        if engine.settings.squeeze.isOn { Badge("Nasazený anamorfot \(engine.settings.squeeze.rawValue)") }
        if engine.settings.lens.isOn { Badge(lensText, color: .accent) }
        if let warning = engine.speedWarning { Badge(warning, color: .orange) }
    }

    /// Volné místo jinak ukazuje stavový řádek.
    @ViewBuilder private var spaceWarning: some View {
        if let minutes = engine.freeMinutes, minutes < 5 { Badge("Zbývá \(minutes) min", color: .red) }
    }

    private var lensText: String {
        let lens = engine.settings.lens
        let parts = [lens.depth ? String(format: "f/%.1f", lens.aperture) : nil, lens.anamorphic ? "Anamorfot" : nil]
        return parts.compactMap { $0 }.joined(separator: " · ")
    }

    private var guideText: String {
        // Výřez se počítá v narovnaném obrazu, tak vyjde i ve střižně.
        let coded = landscapeFrame
        let frame = engine.settings.squeeze.unsqueezed(width: coded.width, height: coded.height)
        let upright = engine.quarterTurns % 2 == 1
        let w = Double(upright ? frame.height : frame.width), h = Double(upright ? frame.width : frame.height)
        let cut = engine.settings.guideAspect.fit(width: w, height: h)
        return "\(engine.settings.guideAspect.rawValue)  \(Int(cut.width) & ~1) × \(Int(cut.height) & ~1)"
    }

    private func tapFocus(_ point: CGPoint, width: Double, height: Double) {
        // S otevřenou lištou první klepnutí jen zavírá, ať se omylem nepřeostří.
        guard panel == nil else { return closePanel() }
        guard engine.phase == .ready, !engine.spot.holding else { return }
        let u = point.x / width, v = point.y / height
        let turned: CGPoint
        switch engine.quarterTurns {
        case 1: turned = CGPoint(x: v, y: 1 - u)
        case 2: turned = CGPoint(x: 1 - u, y: 1 - v)
        case 3: turned = CGPoint(x: 1 - v, y: u)
        default: turned = CGPoint(x: u, y: v)
        }
        let size = landscapeFrame, scale = engine.settings.frame.scale
        let fx = Double(size.width * scale) / Double(engine.rawSize.width)
        let fy = Double(size.height * scale) / Double(engine.rawSize.height)
        engine.focus(at: CGPoint(x: 0.5 + (turned.x - 0.5) * fx, y: 0.5 + (turned.y - 0.5) * fy))
        if engine.settings.lens.depth {
            // Napodobený objektiv ostří na stejné místo jako kamera, obličej poblíž bude sledovat.
            engine.settings.lens.keys = [FocusKey(x: u, y: v)]
        }
        focusPoint = point
        focusID += 1
        let id = focusID
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { if focusID == id { focusPoint = nil } }
    }

    @ViewBuilder private var phaseCover: some View {
        switch engine.phase {
        case .ready: EmptyView()
        case .starting: cover("Spouštím kameru…", busy: true)
        case .calibrating(let text): cover(text, detail: "Namiř na osvětlenou scénu. Dělá se to jen jednou.", busy: true)
        case .denied:
            cover("Aplikace nemá přístup ke kameře", action: AnyView(Button("Otevřít Nastavení") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }))
        case .failed(let text):
            cover(text, action: AnyView(ShareLink("Poslat diagnostiku", item: engine.reportURL)))
        }
    }

    private func cover(_ title: String, detail: String? = nil, busy: Bool = false,
                       action: AnyView? = nil) -> some View {
        VStack(spacing: 12) {
            if busy { ProgressView() }
            Text(title).font(.headline)
            if let detail { Text(detail).font(.subheadline).foregroundStyle(.secondary) }
            action?.buttonStyle(.borderedProminent)
        }
        .multilineTextAlignment(.center)
        .padding(24)
        .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 16))
        .padding()
    }

    // MARK: Stavový řádek

    private var statusBar: some View {
        HStack(spacing: 6) {
            clock
            Spacer(minLength: 4)
            formatButton
            Spacer(minLength: 4)
            meters
        }
        .frame(height: 24)
    }

    /// Na výšku se všechno na jeden řádek nevejde.
    private var tallStatusBar: some View {
        VStack(spacing: 2) {
            HStack { clock; Spacer(); HStack(spacing: 10) { meters } }
            formatButton
        }
    }

    private var clock: some View {
        HStack(spacing: 6) {
            Circle().fill(engine.isRecording ? Color.red : Color(white: 0.35)).frame(width: 9, height: 9)
            Text(timecode).font(.system(size: 17, weight: .semibold).monospacedDigit())
                .foregroundStyle(engine.isRecording ? Color.red : Color.white)
                .fixedSize()
        }
        .accessibilityElement(children: .combine)
    }

    /// Ukazuje formát a otevírá předvolby. Jednotlivě se formát mění v Nastavení.
    private var formatButton: some View {
        let color: Color = panel == .presets ? .accent : .white
        return Button { toggle(.presets) } label: {
            HStack(spacing: 4) {
                Text(formatText)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
            }
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .frame(height: 22)
            .background(Color.tile, in: Capsule())
            // Prstem se dá trefit i kousek vedle.
            .contentShape(Rectangle().inset(by: -8))
        }
        .buttonStyle(.plain)
        .disabled(engine.isRecording)
        .accessibilityLabel("Předvolby, \(formatText)")
    }

    /// Každé klepnutí přepne na další formát filmu.
    private var filmButton: some View {
        let film = engine.settings.film
        return Button {
            engine.settings.film = film.next
            engine.needsRawMonitor()
            UISelectionFeedbackGenerator().selectionChanged()
        } label: {
            Label(film.rawValue, systemImage: "film")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(film == .off ? Color.white : Color.accent)
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(Color.black.opacity(0.6), in: Capsule())
                .contentShape(Rectangle().inset(by: -6))
        }
        .buttonStyle(.plain)
        .disabled(engine.isRecording)
        .accessibilityLabel("Film, \(film.rawValue)")
    }

    /// Napodobený objektiv: hloubka ostrosti a anamorfot.
    private var lensButton: some View {
        let lens = engine.settings.lens
        return Button { withAnimation(.easeOut(duration: 0.15)) { panel = panel == .lens ? nil : .lens } } label: {
            Image(systemName: "camera.aperture")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(lens.isOn ? Color.accent : Color.white)
                .frame(width: 40, height: 36)
                .background(Color.black.opacity(0.6), in: Capsule())
                .contentShape(Rectangle().inset(by: -6))
        }
        .buttonStyle(.plain)
        .disabled(engine.isRecording)
        .accessibilityLabel("Objektiv")
        .accessibilityValue(lens.isOn ? "zapnutý" : "vypnutý")
    }

    private var formatText: String {
        "\(engine.settings.rate.rawValue) fps · \(engine.settings.frame.rawValue) · \(codecText)"
    }

    private var meters: some View {
        Group {
            if engine.settings.recordAudio { AudioMeter(level: engine.audioLevel, clipped: engine.audioClipped) }
            if let minutes = engine.freeMinutes {
                Label(minutes >= 600 ? "\(minutes / 60) h" : "\(minutes) min", systemImage: "internaldrive")
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(minutes < 5 ? Color.red : Color(white: 0.75))
                    .fixedSize()
            }
        }
    }

    private var codecText: String {
        engine.settings.codec == .hevc ? "HEVC \(engine.settings.megabits)" : engine.settings.codec.rawValue
    }

    private var timecode: String {
        let base = engine.settings.rate.base, count = engine.frameCount
        let seconds = count / base
        return String(format: "%02d:%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60, count % base)
    }

    // MARK: Ovládání

    private var leftColumn: some View {
        VStack(spacing: 8) {
            parameterTiles
            Spacer(minLength: 0)
            lensPicker(size: 32)
        }
        .frame(width: 104)
    }

    private var rightColumn: some View {
        VStack(spacing: 10) {
            LazyVGrid(columns: [GridItem(.fixed(48)), GridItem(.fixed(48))], spacing: 8) {
                toolButtons
                ToolButton("Čistý režim", icon: Self.cleanIcon, on: false) { setClean(true) }
            }
            .frame(height: Self.toolsHeight)
            Spacer(minLength: 0)
            recordButton
            Spacer(minLength: 0)
            HStack(spacing: 8) { libraryButton; settingsButton }
        }
        .frame(width: 104)
    }

    private var bottomControls: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) { parameterTiles }
            HStack(spacing: 0) { toolButtons }
            // Obě pružná pole jsou stejně široká, záznam proto zůstává uprostřed.
            HStack(spacing: 4) {
                libraryButton
                lensPicker(size: engine.lenses.count > 2 ? 28 : 32).frame(maxWidth: .infinity)
                recordButton
                RoundButton("Čistý režim", icon: Self.cleanIcon) { setClean(true) }.frame(maxWidth: .infinity)
                settingsButton
            }
        }
        .padding(.bottom, 4)
    }

    // MARK: Čistý režim

    private static let cleanIcon = "arrow.up.left.and.arrow.down.right"
    /// Čtyři řady tlačítek po 40 bodech a tři mezery po 8.
    private static let toolsHeight: CGFloat = 184

    private func setClean(_ on: Bool) {
        panel = nil
        focusPoint = nil // obraz změní velikost, značka by zůstala jinde
        clean = on
    }

    private var cleanExit: some View {
        RoundButton("Zobrazit ovládání", icon: "arrow.down.right.and.arrow.up.left") { setClean(false) }
            .opacity(0.7)
    }

    private var cleanTimecode: some View {
        Text(timecode)
            .font(.system(size: 12, weight: .semibold).monospacedDigit())
            .foregroundStyle(engine.isRecording ? Color.red : Color.white)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
    }

    /// Stejné rozměry jako pravý sloupec: záznam i přepínač zůstanou, kde je prst čeká,
    /// a druhé klepnutí po přepnutí nemůže omylem spustit záznam.
    private var cleanColumn: some View {
        VStack(spacing: 10) {
            cleanExit.frame(height: Self.toolsHeight, alignment: .bottom)
            Spacer(minLength: 0)
            recordButton
            Spacer(minLength: 0)
            cleanTimecode.frame(height: 46)
        }
        .frame(width: 76)
        .padding(.vertical, 8)
    }

    /// Totéž na výšku: stejné rozložení jako spodní řada ovládání.
    private var cleanRow: some View {
        HStack(spacing: 4) {
            cleanTimecode.frame(maxWidth: .infinity)
            recordButton
            HStack(spacing: 4) {
                cleanExit.frame(maxWidth: .infinity)
                Color.clear.frame(width: 46, height: 46)
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 4)
    }

    @ViewBuilder private var parameterTiles: some View {
        let s = engine.liveShutter
        ParameterTile(title: "Závěrka", value: engine.shutter == .auto ? "Auto" : angleText,
                      detail: s > 0 ? "1/\(Int((1 / s).rounded()))" : " ", active: panel == .shutter) {
            toggle(.shutter)
        }
        ParameterTile(title: "ISO", value: engine.liveISO > 0 ? "\(Int(engine.liveISO.rounded()))" : "–",
                      detail: engine.isoLocked == nil ? "Auto" : "Ručně", active: panel == .iso) { toggle(.iso) }
        ParameterTile(title: "Bílá", value: whiteText.0, detail: whiteText.1, active: panel == .white) {
            toggle(.white)
        }
        ParameterTile(title: "Ostření", value: focusText, detail: String(format: "%.2f", engine.liveLens),
                      active: panel == .focus) { toggle(.focus) }
    }

    private var angleText: String {
        guard case .angle(let a) = engine.shutter else { return "Auto" }
        return a == a.rounded() ? "\(Int(a))°" : String(format: "%.1f°", a)
    }

    private var whiteText: (String, String) {
        switch engine.white {
        case .auto: return ("Auto", "AWB")
        case .locked: return ("Zámek", "AWB")
        case .manual(let kelvin, let tint): return ("\(Int(kelvin)) K", tint == 0 ? "Ručně" : String(format: "%+.0f", tint))
        }
    }

    private var focusText: String {
        switch engine.focus {
        case .auto: return "AF"
        case .locked: return "Zámek"
        case .manual: return "MF"
        }
    }

    @ViewBuilder private var toolButtons: some View {
        ToolButton("Mřížka", icon: "grid", on: engine.settings.grid, hold: { open(.view) }) { engine.settings.grid.toggle() }
        ToolButton("Výřez", icon: "rectangle.center.inset.filled", on: engine.settings.guide, hold: {
            engine.settings.guide = true
            open(.guide)
        }) {
            // S otevřenou lištou se jen zavře a výřez zůstane zapnutý.
            if panel == .guide { return closePanel() }
            engine.settings.guide.toggle()
            if engine.settings.guide { open(.guide) }
        }
        ToolButton("Vodováha", icon: "level", on: engine.settings.level) { engine.settings.level.toggle() }
        ToolButton("Zebra", icon: "circle.lefthalf.striped.horizontal", on: engine.settings.zebra,
                   hold: { open(.view) }) {
            engine.settings.zebra.toggle()
            if engine.settings.zebra { engine.needsRawMonitor() }
        }
        ToolButton("Zvýraznění ostrosti", icon: "camera.metering.center.weighted", on: engine.settings.peaking) {
            engine.settings.peaking.toggle()
            if engine.settings.peaking { engine.needsRawMonitor() }
        }
        ToolButton("Lupa", icon: "plus.magnifyingglass", on: engine.loupe) {
            engine.loupe.toggle()
            if engine.loupe { engine.needsRawMonitor() }
        }
        ToolButton("Náhled", icon: "slider.horizontal.3", on: panel == .view) { toggle(.view) }
    }

    private func toggle(_ next: Panel) {
        panel == next ? closePanel() : open(next)
    }

    private func open(_ next: Panel) {
        withAnimation(.easeOut(duration: 0.15)) { panel = next }
    }

    private func closePanel() {
        withAnimation(.easeOut(duration: 0.15)) { panel = nil }
    }

    private func lensPicker(size: CGFloat) -> some View {
        HStack(spacing: size < 32 ? 3 : 4) {
            ForEach(engine.lenses) { lens in
                Button(lens.label) { engine.select(lens) }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(lens == engine.lens ? Color.black : Color.white)
                    .frame(width: size, height: size)
                    .background(lens == engine.lens ? Color.accent : Color.tile, in: Circle())
            }
        }
        .disabled(engine.isRecording || engine.isSaving)
        .opacity(engine.isRecording ? 0.4 : 1)
    }

    private var recordButton: some View {
        Button { engine.toggleRecording() } label: {
            ZStack {
                Circle().stroke(Color.white, lineWidth: 4).frame(width: 68, height: 68)
                if engine.isSaving {
                    ProgressView()
                } else {
                    RoundedRectangle(cornerRadius: engine.isRecording ? 6 : 28)
                        .fill(Color.red)
                        .frame(width: engine.isRecording ? 28 : 56, height: engine.isRecording ? 28 : 56)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: engine.isRecording)
        }
        .buttonStyle(.plain)
        .disabled(engine.phase != .ready || engine.isSaving)
        .accessibilityLabel(engine.isRecording ? "Zastavit záznam" : "Spustit záznam")
    }

    private var libraryButton: some View {
        RoundButton("Klipy", icon: "film.stack") { showLibrary = true }.disabled(engine.isRecording)
    }

    private var settingsButton: some View {
        RoundButton("Nastavení", icon: "gearshape") { showSettings = true }.disabled(engine.isRecording)
    }

    // MARK: Lišty

    @ViewBuilder private var openPanel: some View {
        if let panel {
            HStack(alignment: .top, spacing: 8) {
                switch panel {
                case .shutter: ShutterPanel(engine: engine)
                case .iso: ISOPanel(engine: engine)
                case .white: WhitePanel(engine: engine)
                case .focus: FocusPanel(engine: engine)
                case .guide: GuidePanel(settings: $engine.settings)
                case .view: ViewPanel(engine: engine)
                case .presets: PresetsPanel(engine: engine) { closePanel() }
                case .slate: SlatePanel(settings: $engine.settings) { showShots = true }
                case .ghost: GhostPanel(ghost: ghost)
                case .lens: LiveLensPanel(engine: engine)
                }
                Button { closePanel() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(Color.tile, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Zavřít lištu")
            }
            .padding(10)
            .frame(maxWidth: 480)
            .background(Color.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 12))
            .padding(8)
            .transition(.opacity)
        }
    }
}
