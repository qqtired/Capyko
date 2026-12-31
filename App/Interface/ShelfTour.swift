import SwiftUI

enum ShelfLesson: Int {
    case space = 1, browse, search, examples
}

enum SamplePurpose { case welcome, lesson, empty, appearance }

extension Session {
    func showTour() {
        guard !demo, options.wasWelcomed else { return }
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != getpid() {
            destination = front
        }
        presentSamples(.lesson)
    }

    /// One private session supplies the welcome screen, walkthrough and empty
    /// shelf. Its cards are never imported into the recording session.
    func presentSamples(_ purpose: SamplePurpose) {
        guard purpose == .lesson || !options.examplesDismissed else { return }
        samplePurpose = purpose
        if let sample = preparedSample, sample.options.language != options.language {
            sample.stop()
            preparedSample = nil
        }
        if let sample = preparedSample {
            tour = sample
            displaySamples(sample)
            return
        }
        guard tour == nil else { return }
        let sample: Session
        do { sample = try Session(demo: true) }
        catch {
            samplePurpose = nil
            if purpose == .welcome { welcome?.bringForward() }
            notice(error.localizedDescription)
            return
        }
        sample.model.recordingOptions = options
        sample.options.language = options.language
        sample.start(offline: true)
        sample.panel.onUserHeight = { [weak self] height, commit in
            self?.shelfResized(height, commit: commit)
        }
        sample.model.finishLesson = { [weak self] in
            guard let self else { return }
            self.endTour(openHistory: self.samplePurpose == .lesson)
        }
        sample.model.removeExamples = { [weak self, weak sample] in
            guard let self, let sample, self.tour === sample, sample.model.lesson == .examples else { return }
            self.options.examplesDismissed = true
            self.options.hasSeenTour = true
            let purpose = self.samplePurpose
            self.options.showExamplesWhileEmpty = false
            self.endTour(openHistory: false)
            self.preparedSample = nil
            sample.stop()
            if purpose == .appearance {
                self.model.masked = self.options.hideDuringScreenSharing
                self.model.open()
                if !self.offline { self.panel.present(options: self.options, alongside: self.settings) }
            } else if purpose == .empty && !self.offline {
                self.showShelf()
            }
        }
        sample.model.perform = { [weak self, weak sample] action in
            guard let self, let sample, self.tour === sample else { return }
            switch action {
            case .removeExamples:
                sample.closePreview()
                sample.model.confirmation = .removeExamples
            case .activate(let plain), .copy(let plain): self.copyExample(sample, plain: plain)
            case .settings: if !sample.panel.previewOnly { self.showSettings() }
            case .close: self.endTour(openHistory: false)
            case .preview: sample.action(.preview)
            default: break
            }
        }
        tour = sample
        tourStart = Task { [weak self] in
            do {
                try await DemoLibrary.populateTour(sample.library)
                guard let self, self.tour === sample, !Task.isCancelled else { return }
                self.preparedSample = sample
                self.displaySamples(sample)
            } catch {
                guard let self, self.tour === sample else { return }
                self.endTour(openHistory: false)
                self.welcome?.bringForward()
                self.notice(error.localizedDescription)
            }
        }
    }

    // An explicit copy should paste normally, but no running Capyko instance
    // should treat a tutorial card as the user's first real history item.
    func copyExample(_ sample: Session, plain: Bool) {
        guard sample === tour, samplePurpose == .welcome || samplePurpose == .empty,
              let card = sample.model.primary else { return }
        let before = transfer.changeCount
        sample.copyTask?.cancel()
        sample.copyTask = Task { [weak self, weak sample] in
            guard let self, let sample else { return }
            do {
                let contents = try await sample.library.resolve([card.id])
                try Task.checkCancellation()
                guard tour === sample, samplePurpose == .welcome || samplePurpose == .empty else { return }
                try transfer.write(contents, plain: plain, expecting: before, transient: true)
                if samplePurpose == .empty {
                    let target = destination
                    if !options.shelfPinned { endTour(openHistory: false) }
                    if let target, !target.isTerminated, NSApp.isActive {
                        NSApp.yieldActivation(to: target)
                        target.activate()
                    }
                }
                if !offline {
                    feedback.show(tr("Скопировано. Нажмите ⌘V для вставки.", "Copied. Press ⌘V to paste."),
                                  above: tour?.panel)
                }
            } catch { model.report(error) }
        }
    }

    func syncSamples() {
        guard let sample = tour else { return }
        let target = sample.options
        // The animated walkthrough and welcome window are composed for the bottom strip.
        let position: ShelfPosition = samplePurpose == .lesson || samplePurpose == .welcome ? .bottom : options.shelfPosition
        if target.shelfPosition != position { target.shelfPosition = position }
        if target.shelfWidth != options.shelfWidth { target.shelfWidth = options.shelfWidth }
        if target.shelfPinned != options.shelfPinned { target.shelfPinned = options.shelfPinned }
        sample.panel.hidesOnDeactivate = samplePurpose == .appearance && !options.shelfPinned
        let short = samplePurpose == .welcome && (welcome?.screen?.visibleFrame.height ?? 1000) < 815
        let height = short && options.shelfHeight == 0 ? 266 : options.shelfHeight
        if target.shelfHeight != height { target.shelfHeight = height }
        if target.appearance != options.appearance { target.appearance = options.appearance }
        if target.shelfTint != options.shelfTint { target.shelfTint = options.shelfTint }
        if target.reduceMotion != options.reduceMotion { target.reduceMotion = options.reduceMotion }
        if target.showTime != options.showTime { target.showTime = options.showTime }
        if target.showSource != options.showSource { target.showSource = options.showSource }
        if target.showHints != options.showHints { target.showHints = options.showHints }
        sample.model.hints = samplePurpose == .appearance && options.showHints
    }

    private func displaySamples(_ sample: Session) {
        guard let purpose = samplePurpose else { return }
        syncSamples()
        let host = purpose == .welcome ? welcome : purpose == .appearance ? settings : nil
        let playing = purpose == .lesson
        sample.model.playback.stop()
        sample.closePreview()
        sample.model.confirmation = nil
        sample.model.lesson = playing ? .space : .examples
        sample.model.header.switchBoard(nil)
        if purpose == .welcome && !sample.model.isPresented && !offline {
            // Don't expose the wizard alone while the sample rows are still loading.
            sample.model.open { [weak self, weak sample] in
                guard let self, let sample, self.tour === sample, self.samplePurpose == .welcome else { return }
                self.displaySamples(sample)
            }
            return
        }
        if !sample.model.isPresented { sample.model.open() }
        sample.panel.level = purpose == .welcome ? .normal : .floating
        sample.panel.previewOnly = host != nil
        sample.panel.companion = host
        if let host, let screen = host.screen {
            let area = screen.visibleFrame
            let position = sample.options.shelfPosition
            let reserved = position.isSide ? host.minSize.width : purpose == .welcome ? host.frame.height : 330
            let shelf = FloatingShelf.placement(visible: area, height: sample.options.shelfExtent,
                                                reserved: reserved, position: position)
            let layout = AppearanceLayout.frame(host.frame, above: shelf, in: area, position: position)
            if host.frame != layout { host.setFrame(layout, display: true) }
            sample.panel.align(options: sample.options, on: screen)
        }
        guard !offline else { return }
        if purpose == .welcome, let welcome, !welcome.isVisible {
            sample.panel.contentView?.layoutSubtreeIfNeeded()
            welcome.contentView?.layoutSubtreeIfNeeded()
            welcome.bringForward()
        }
        if sample.panel.isVisible {
            if host == nil { sample.panel.makeKeyAndOrderFront(nil) }
        } else {
            sample.panel.present(options: sample.options, alongside: host, walkthrough: purpose != .empty)
        }
        if playing {
            sample.model.playback.start(sample)
            options.hasSeenTour = true
        }
    }

    func endTour(openHistory: Bool) {
        guard let sample = tour else { return }
        if openHistory && samplePurpose == .lesson && options.showExamplesWhileEmpty {
            options.hasSeenTour = true
            presentSamples(.empty)
            return
        }
        tour = nil
        samplePurpose = nil
        tourStart?.cancel()
        tourStart = nil
        sample.model.playback.stop()
        sample.hideShelf(restore: false, immediate: true)
        if preparedSample !== sample { sample.stop() }
        if openHistory {
            options.hasSeenTour = true
            showShelf()
        } else { destination = nil }
    }
}

/// The animation calls the same selection, preview and search actions as the
/// keyboard. It never sends synthetic input to the system.
@MainActor
final class TourPlayback: ObservableObject {
    enum Cue: CaseIterable {
        case enter, preview, browse, close, find, type, name, suffix, end
        var search: Bool { self == .find || self == .type || self == .name || self == .suffix }
        var title: String {
            switch self {
            case .preview: tr("Предпросмотр", "Preview a card")
            case .browse: tr("Листайте карточки", "Browse cards")
            case .close: tr("Закрыть просмотр", "Close preview")
            case .find: tr("Поиск по истории", "Search your history")
            case .type: tr("По типу", "By type")
            case .name: tr("По названию", "By name")
            case .suffix: tr("По расширению", "By extension")
            default: ""
            }
        }
        var example: String {
            switch self {
            case .type: tr("изображение", "image")
            case .name: tr("Расчёты", "Estimates")
            case .suffix: ".png"
            default: ""
            }
        }
    }

    @Published private(set) var cue: Cue = .enter
    @Published private(set) var pressed: String?
    @Published private(set) var paused = false
    @Published private(set) var manual = false
    @Published private(set) var found = false
    private(set) var typing = false
    private weak var session: Session?
    private var task: Task<Void, Never>?
    private var speed = 1.0

    func start(_ sample: Session, speed: Double = 1) {
        guard sample.demo, sample.model.lesson != nil else { return }
        stop()
        self.session = sample
        self.speed = speed
        let model = sample.model
        sample.closePreview()
        model.lesson = .space
        model.header.reset()
        paused = false
        manual = false
        cue = .enter
        task = Task { [weak self] in
            guard let self else { return }
            do { try await play(sample) } catch { /* Closed or handed over to the user. */ }
        }
    }

    func togglePause() { paused.toggle() }
    func replay() {
        guard let session else { return }
        start(session, speed: speed)
    }
    func takeControl() {
        guard task != nil else { return }
        stop()
        manual = true
        // Submit an incomplete animated search before the user continues typing.
        if let model = session?.model, model.header.searching, model.header.query != model.query {
            let text = model.header.query.search
            model.header.reset()
            model.header.search(text)
        }
    }
    func stop() {
        task?.cancel()
        task = nil
        pressed = nil
        found = false
        typing = false
    }

    private func hold(_ milliseconds: Int) async throws {
        var left = max(1, Int(Double(milliseconds) / speed))
        while left > 0 || paused {
            let tick = min(40, max(1, left))
            try await Task.sleep(for: .milliseconds(paused ? 50 : tick))
            if !paused { left -= tick }
        }
        try Task.checkCancellation()
    }

    private func tap(_ key: String, action: () -> Void) async throws {
        pressed = key
        try await hold(135)
        action()
        try await hold(110)
        pressed = nil
    }

    private func play(_ app: Session) async throws {
        let model = app.model
        let reduced = app.options.reduceMotion || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        try await hold(600)
        while model.loading { try await hold(40) }
        guard let first = model.cards.first else { model.finishLesson?(); return }
        model.focus(first)
        cue = .preview
        try await hold(1680)
        try await tap("space") { app.showPreview(first) }
        await app.previewTask?.value
        try await hold(1330)
        cue = .browse
        try await hold(650)
        for direction in [1, 1, -1] {
            try await tap(direction > 0 ? "right" : "left") { model.move(direction, extend: false) }
            await app.previewTask?.value
            try await hold(1060)
        }
        cue = .close
        try await hold(740)
        try await tap("space") { app.closePreview() }
        try await hold(430)
        cue = .find
        try await hold(1250)
        try await tap("find") { model.header.search("") }
        try await hold(450)
        for phase in [Cue.type, .name, .suffix] {
            cue = phase
            found = false
            let term = phase.example
            typing = true
            model.header.type("")
            try await hold(350)
            if !reduced {
                for count in 1..<term.count {
                    model.header.type(String(term.prefix(count)))
                    model.header.dismissSuggestions()
                    try await hold(85)
                }
            }
            typing = false
            model.header.type(term)
            model.header.dismissSuggestions()
            while model.loading { try await hold(40) }
            found = !model.cards.isEmpty
            try await hold(1870)
        }
        found = false
        model.header.reset()
        cue = .end
        try await hold(1250)
        model.finishLesson?()
    }
}

struct TourTargets: PreferenceKey {
    enum Element { case card, second, search }
    static var defaultValue: [Element: Anchor<CGRect>] { [:] }
    static func reduce(value: inout [Element: Anchor<CGRect>], nextValue: () -> [Element: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, last in last })
    }
}

struct TourOverlay: View {
    @ObservedObject var model: ShelfModel
    @ObservedObject var player: TourPlayback
    let targets: [TourTargets.Element: Anchor<CGRect>]
    let reduceMotion: Bool
    @Environment(\.accessibilityReduceMotion) private var systemReduced
    private var still: Bool { systemReduced || reduceMotion }
    private var glow: Color { Color(red: 0.38, green: 1, blue: 0.91) }
    private var cue: TourPlayback.Cue { player.cue }
    private var motion: Animation? { still ? nil : .smooth(duration: 0.38) }

    var body: some View {
        GeometryReader { geo in
            let card = targets[.card].map { geo[$0].insetBy(dx: -6, dy: -6) }
            let result = targets[.second].map { (card ?? .null).union(geo[$0].insetBy(dx: -6, dy: -6)) } ?? card
            let search = targets[.search].map { geo[$0].insetBy(dx: -5, dy: -5) }
            let focus = cue.search ? search : card
            ZStack(alignment: .topTrailing) {
                if !player.manual, cue != .enter, cue != .end, let focus {
                    spotlight(focus, extra: player.found ? result : nil, size: geo.size)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
                controls.padding(.trailing, 19).padding(.top, 15)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topTrailing)
            .animation(motion, value: cue)
        }
    }

    private func spotlight(_ frame: CGRect, extra: CGRect?, size: CGSize) -> some View {
        let radius: CGFloat = cue.search ? 14 : 23
        let right = frame.maxX + 24 + 140
        let left = frame.minX - 24 - 140
        let searchX = min(size.width - 130, max(size.width / 2, (extra?.maxX ?? 0) + 125))
        let x = cue.search ? searchX : (right < size.width - 148 ? right : max(152, left))
        let y = cue.search ? 123 : frame.midY
        return ZStack {
            TourShade(focus: frame, radius: radius, result: extra)
                .fill(.black.opacity(0.56), style: FillStyle(eoFill: true))
                .animation(motion, value: frame)
            ring(frame, radius: radius)
            if let extra { ring(extra, radius: 23).transition(.opacity) }
            caption
                .position(x: x, y: y)
                .animation(motion, value: frame)
            if cue == .find {
                Image(systemName: "cursorarrow")
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(.white)
                    .shadow(color: .black, radius: 2, y: 1)
                    .scaleEffect(player.pressed == "find" && !still ? 0.77 : 1)
                    .position(x: frame.midX + 12, y: frame.midY + 15)
                    .animation(motion, value: frame)
                    .animation(still ? nil : .smooth(duration: 0.12), value: player.pressed)
            }
        }
        .frame(width: size.width, height: size.height)
        .animation(motion, value: player.found)
    }

    private func ring(_ frame: CGRect, radius: CGFloat) -> some View {
        let active = player.pressed != nil
        return RoundedRectangle(cornerRadius: radius, style: .continuous)
            .strokeBorder(.linearGradient(colors: [.white, glow, glow.opacity(0.8)], startPoint: .topLeading, endPoint: .bottomTrailing),
                          lineWidth: active ? 3 : 1.8)
            .shadow(color: glow.opacity(0.9), radius: active ? 9 : 4)
            .shadow(color: glow.opacity(active ? 0.78 : 0.47), radius: 15)
            .frame(width: frame.width, height: frame.height)
            .position(x: frame.midX, y: frame.midY)
            .animation(motion, value: frame)
            .animation(still ? nil : .easeOut(duration: 0.16), value: active)
    }

    private var caption: some View {
        HStack(spacing: 12) {
            if cue == .browse {
                HStack(spacing: 5) { key("left", "←"); key("right", "→") }
            } else if cue == .find {
                key("find", "⌘ F")
            } else if !cue.search {
                key("space", tr("Пробел", "Space"))
            } else {
                Image(systemName: cue == .type ? "photo" : cue == .name ? "textformat" : "doc")
                    .font(.system(size: 17, weight: .medium)).foregroundStyle(glow)
            }
            Text(cue.title).font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
        }
        .fixedSize()
        .padding(.horizontal, 16).frame(height: 58)
        .background(Color(red: 0.085, green: 0.12, blue: 0.15).opacity(0.98), in: .rect(cornerRadius: 17))
        .overlay(RoundedRectangle(cornerRadius: 17).strokeBorder(.white.opacity(0.18)))
        .shadow(color: .black.opacity(0.26), radius: 12, y: 5)
        .id(cue)
        .transition(.opacity)
    }

    private func key(_ code: String, _ label: String) -> some View {
        let down = player.pressed == code
        return Text(label)
            .font(.system(size: code == "space" ? 14 : 17, weight: .semibold, design: .rounded))
            .foregroundStyle(Color(red: 0.045, green: 0.12, blue: 0.14))
            .padding(.horizontal, code == "space" ? 17 : 10)
            .frame(height: 29)
            .background {
                RoundedRectangle(cornerRadius: 7)
                    .fill(down ? glow : .white)
                    .shadow(color: down ? glow.opacity(0.7) : .gray, radius: down ? 7 : 0, y: down ? 0 : 3)
            }
            .offset(y: down && !still ? 2 : -1)
            .animation(still ? nil : .easeInOut(duration: 0.1), value: down)
    }

    private var controls: some View {
        HStack(spacing: 5) {
            if !player.manual {
                Button { player.togglePause() } label: {
                    Image(systemName: player.paused ? "play.fill" : "pause.fill")
                        .frame(width: 28, height: 28)
                }
                .help(player.paused ? tr("Продолжить", "Play") : tr("Пауза", "Pause"))
                .accessibilityLabel(player.paused ? tr("Продолжить", "Play") : tr("Пауза", "Pause"))
            }
            Button { player.replay() } label: {
                Image(systemName: "arrow.counterclockwise").frame(width: 28, height: 28)
            }
            .help(tr("Сначала", "Replay"))
            .accessibilityLabel(tr("Сначала", "Replay"))
            Divider().overlay(.white.opacity(0.25)).frame(height: 15)
            Button(player.manual || cue == .end ? tr("К истории", "Open history") : tr("Пропустить", "Skip")) {
                model.finishLesson?()
            }
            .padding(.horizontal, 7)
        }
        .buttonStyle(.plain).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
        .padding(.horizontal, 6).frame(height: 34)
        .background(.black.opacity(0.72), in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.19)))
    }
}

private struct TourShade: Shape {
    var focus: CGRect
    let radius: CGFloat
    let result: CGRect?

    var animatableData: CGRect.AnimatableData {
        get { focus.animatableData }
        set { focus.animatableData = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path(rect)
        path.addRoundedRect(in: focus, cornerSize: CGSize(width: radius, height: radius), style: .continuous)
        if let result {
            path.addRoundedRect(in: result, cornerSize: CGSize(width: 23, height: 23), style: .continuous)
        }
        return path
    }
}
