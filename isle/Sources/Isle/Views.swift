import SwiftUI

enum Palette {
    static let primary = Color.white
    static let secondary = Color.white.opacity(0.62)
    static let muted = Color.white.opacity(0.4)
    static let surface = Color(white: 0.14)
    static let surfaceHover = Color(white: 0.19)
    static let surfacePressed = Color(white: 0.1)
    static let track = Color.white.opacity(0.12)
    static let accent = Color(red: 0.19, green: 0.82, blue: 0.35)
    static let record = Color(red: 1, green: 0.27, blue: 0.23)
    static let timer = Color(red: 1, green: 0.62, blue: 0.04)
}

struct NotchMetrics: Equatable {
    var width: CGFloat = 185
    var height: CGFloat = 32

    func size(for presentation: Presentation) -> CGSize {
        switch presentation {
        case .notch: return CGSize(width: width, height: height)
        case .compact: return CGSize(width: width + 2 * 84, height: height)
        case .flash: return CGSize(width: width + 2 * 96, height: height)
        case .request: return CGSize(width: 560, height: 0)
        case .hub: return CGSize(width: 700, height: 0)
        case .drop: return CGSize(width: 640, height: 0)
        }
    }
}

struct IslandShape: Shape {
    var radius: CGFloat
    var ear: CGFloat = 6

    var animatableData: CGFloat {
        get { radius }
        set { radius = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let r = min(radius, (rect.width - 2 * ear) / 2, rect.height / 2)
        let left = rect.minX + ear, right = rect.maxX - ear, bottom = rect.maxY
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: left, y: rect.minY + ear), control: CGPoint(x: left, y: rect.minY))
        path.addLine(to: CGPoint(x: left, y: bottom - r))
        path.addQuadCurve(to: CGPoint(x: left + r, y: bottom), control: CGPoint(x: left, y: bottom))
        path.addLine(to: CGPoint(x: right - r, y: bottom))
        path.addQuadCurve(to: CGPoint(x: right, y: bottom - r), control: CGPoint(x: right, y: bottom))
        path.addLine(to: CGPoint(x: right, y: rect.minY + ear))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY), control: CGPoint(x: right, y: rect.minY))
        path.closeSubpath()
        return path
    }
}

struct IslandFrameKey: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

struct IslandView: View {
    @ObservedObject var model: IslandModel
    let metrics: NotchMetrics
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var heights: [String: CGFloat] = [:]

    var body: some View {
        let presentation = model.presentation
        let target = metrics.size(for: presentation)
        let expanded = target.height == 0
        let key = presentation.layoutKey
        let shape = CGSize(width: target.width, height: expanded ? (heights[key] ?? metrics.height) : target.height)
        let radius: CGFloat = expanded ? 28 : 10
        let motion: Animation = reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.5, dampingFraction: 1)

        ZStack(alignment: .top) {
            IslandShape(radius: radius)
                .fill(presentation == .notch ? Color.clear : Color.black)
            content(presentation, width: target.width - 12, expanded: expanded)
        }
        .frame(width: shape.width, height: shape.height, alignment: .top)
        .clipShape(IslandShape(radius: radius))
        .background(GeometryReader { proxy in
            Color.clear.preference(key: IslandFrameKey.self, value: proxy.frame(in: .global))
        })
        .animation(motion, value: presentation)
        .animation(motion, value: shape)
        .onPreferenceChange(ContentHeightKey.self) { measured in
            MainActor.assumeIsolated { heights.merge(measured) { $1 } }
        }
        .modifier(ShelfDrop(model: model))
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private func content(_ presentation: Presentation, width: CGFloat, expanded: Bool) -> some View {
        let key = presentation.layoutKey
        Group {
            switch presentation {
            case .notch:
                Color.clear.frame(width: width, height: metrics.height)
            case .compact(let compact):
                CompactView(model: model, compact: compact, notchWidth: metrics.width)
                    .frame(width: width, height: metrics.height)
            case .flash(let flash):
                FlashView(flash: flash, notchWidth: metrics.width)
                    .frame(width: width, height: metrics.height)
            case .request(let id):
                if let request = model.requests.first(where: { $0.id == id }) {
                    RequestView(model: model, request: request, queued: model.requests.count - 1)
                        .id(request.id)
                        .padding(.top, metrics.height)
                        .frame(width: width)
                        .fixedSize(horizontal: false, vertical: true)
                        .measured(key)
                }
            case .hub:
                HubView(model: model, notch: metrics)
                    .frame(width: width)
                    .fixedSize(horizontal: false, vertical: true)
                    .measured(key)
            case .drop:
                DropView(model: model)
                    .padding(.top, metrics.height)
                    .frame(width: width)
                    .fixedSize(horizontal: false, vertical: true)
                    .measured(key)
            }
        }
        .transition(.islandContent)
    }
}

struct ContentHeightKey: PreferenceKey {
    static var defaultValue: [String: CGFloat] = [:]
    static func reduce(value: inout [String: CGFloat], nextValue: () -> [String: CGFloat]) {
        value.merge(nextValue()) { $1 }
    }
}

private extension View {
    func measured(_ key: String) -> some View {
        background(GeometryReader { proxy in
            Color.clear.preference(key: ContentHeightKey.self, value: [key: proxy.size.height])
        })
    }
}

extension Presentation {
    var layoutKey: String {
        switch self {
        case .notch: return "notch"
        case .compact: return "compact"
        case .flash: return "flash"
        case .request(let id): return "request-\(id)"
        case .drop: return "drop"
        case .hub: return "hub"
        }
    }
}

private struct Sides<Leading: View, Trailing: View>: View {
    let notchWidth: CGFloat
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 8) { leading }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 12)
            Spacer().frame(width: notchWidth - 12)
            HStack(spacing: 8) { trailing }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.trailing, 12)
        }
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(Palette.primary)
        .lineLimit(1)
    }
}

struct Ring: View {
    let progress: Double
    var size: CGFloat = 16
    var line: CGFloat = 2.5
    var color: Color = Palette.accent

    var body: some View {
        ZStack {
            Circle().stroke(Palette.track, lineWidth: line)
            Circle()
                .trim(from: 0, to: max(0.001, min(1, progress)))
                .stroke(color, style: StrokeStyle(lineWidth: line, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .opacity(progress > 0.002 ? 1 : 0)
        }
        .frame(width: size, height: size)
    }
}

struct CompactView: View {
    @ObservedObject var model: IslandModel
    let compact: Presentation.Compact
    let notchWidth: CGFloat

    var body: some View {
        switch compact {
        case .screenRecording:
            Sides(notchWidth: notchWidth) {
                Image(systemName: "record.circle").foregroundStyle(Palette.record)
            } trailing: {
                if let since = model.screenRecordingSince {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text(clock(context.date.timeIntervalSince(since))).monospacedDigit()
                    }
                }
            }
        case .voice:
            Sides(notchWidth: notchWidth) {
                Image(systemName: "waveform").foregroundStyle(Palette.record)
            } trailing: {
                Waveform(levels: Array(model.voiceLevels.suffix(8)), color: Palette.record, bar: 2.5, height: 14)
                if let since = model.voiceSince {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text(clock(context.date.timeIntervalSince(since))).monospacedDigit()
                    }
                }
            }
        case .agents(let working, let waiting):
            Sides(notchWidth: notchWidth) {
                ForEach(model.activeHosts, id: \.self) { host in
                    AppIcon(bundleID: host, fallback: AppIcon.name(of: host) ?? "", size: 18)
                }
                Text("\(working + waiting)").foregroundStyle(Palette.primary).monospacedDigit()
            } trailing: {
                if waiting > 0 {
                    Text("Ждёт").foregroundStyle(Palette.accent)
                } else if let limit = model.usage.fiveHour {
                    Ring(progress: limit.percent / 100)
                    Text("\(Int(limit.percent.rounded()))%").foregroundStyle(Palette.primary).monospacedDigit()
                } else if let start = model.oldestWorkingStart {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text(clock(context.date.timeIntervalSince(start))).foregroundStyle(Palette.primary).monospacedDigit()
                    }
                }
            }
        case .timer:
            Sides(notchWidth: notchWidth) {
                Image(systemName: "timer").font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.timer)
            } trailing: {
                if let timer = model.timer {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let left = timer.remaining(at: context.date)
                        HStack(spacing: 8) {
                            Ring(progress: left / timer.total, color: Palette.timer)
                            Text(clock(left)).monospacedDigit()
                        }
                    }
                }
            }
        case .awake:
            Sides(notchWidth: notchWidth) {
                Image(systemName: "cup.and.saucer.fill").font(.system(size: 13, weight: .semibold))
            } trailing: {
                switch model.awake {
                case .until(let end, _):
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        Text(KeepAwake.left(end.timeIntervalSince(context.date), short: true)).monospacedDigit()
                    }
                default:
                    Text("Всегда")
                }
            }
        case .music:
            Sides(notchWidth: notchWidth) {
                Artwork(image: model.music?.artwork, size: 20, radius: 5)
            } trailing: {
                Equalizer(playing: model.music?.playing == true)
            }
        }
    }
}

struct FlashView: View {
    let flash: Flash
    let notchWidth: CGFloat

    var body: some View {
        Sides(notchWidth: notchWidth) {
            switch flash {
            case .volume(_, let muted):
                Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
            case .brightness:
                Image(systemName: "sun.max.fill")
            case .charging:
                Text("Зарядка")
            case .agentDone(let agent, _):
                AppIcon(bundleID: agent.bundleID, fallback: agent.title, size: 18)
            }
        } trailing: {
            switch flash {
            case .volume(let value, let muted):
                LevelBar(value: muted ? 0 : Double(value))
            case .brightness(let value):
                LevelBar(value: Double(value))
            case .charging(let percent):
                Ring(progress: Double(percent) / 100)
                Text("\(percent)%").foregroundStyle(Palette.primary).monospacedDigit()
            case .agentDone:
                Text("Готово").foregroundStyle(Palette.accent)
            }
        }
    }
}

struct LevelBar: View {
    let value: Double

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.track)
                Capsule().fill(Palette.primary).frame(width: proxy.size.width * max(0, min(1, value)))
            }
        }
        .frame(width: 64, height: 4)
        .animation(.smooth(duration: 0.2), value: value)
    }
}

struct Artwork: View {
    let image: NSImage?
    let size: CGFloat
    let radius: CGFloat

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                Palette.surface.overlay(Image(systemName: "music.note").foregroundStyle(Palette.muted))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

struct Equalizer: View {
    let playing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if Snapshots.active {
            HStack(alignment: .center, spacing: 2) {
                ForEach([0.5, 0.9, 0.65, 0.8], id: \.self) { level in
                    Capsule().fill(Palette.secondary).frame(width: 2.5, height: playing ? 14 * level : 3)
                }
            }
            .frame(width: 16, height: 14)
        } else {
            EqualizerLayers(playing: playing && !reduceMotion).frame(width: 16, height: 14)
        }
    }
}

private struct EqualizerLayers: NSViewRepresentable {
    let playing: Bool

    func makeNSView(context: Context) -> EqualizerView { EqualizerView() }
    func updateNSView(_ view: EqualizerView, context: Context) { view.set(playing: playing) }
}

final class EqualizerView: NSView {
    private var bars: [CALayer] = []
    private var playing: Bool?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for index in 0..<4 {
            let bar = CALayer()
            bar.backgroundColor = NSColor.white.withAlphaComponent(0.62).cgColor
            bar.cornerRadius = 1.25
            bar.frame = CGRect(x: CGFloat(index) * 4.5, y: 0, width: 2.5, height: 14)
            layer?.addSublayer(bar)
            bars.append(bar)
        }
    }

    required init?(coder: NSCoder) { nil }

    func set(playing: Bool) {
        guard playing != self.playing else { return }
        self.playing = playing
        for (index, bar) in bars.enumerated() {
            bar.removeAllAnimations()
            if playing {
                let pulse = CABasicAnimation(keyPath: "transform.scale.y")
                pulse.fromValue = 0.3
                pulse.toValue = 1.0
                pulse.duration = 0.42 + Double(index) * 0.11
                pulse.autoreverses = true
                pulse.repeatCount = .infinity
                pulse.timeOffset = Double(index) * 0.17
                pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                bar.add(pulse, forKey: "pulse")
            } else {
                bar.transform = CATransform3DMakeScale(1, 3 / 14, 1)
            }
        }
    }
}

private struct Header: View {
    var icon: String? = nil
    let caption: String
    let title: String
    let trailingCaption: String
    let trailing: String

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            if let icon { AppIcon(bundleID: icon, fallback: "", size: 36) }
            VStack(alignment: .leading, spacing: 2) {
                Text(caption).font(.system(size: 11)).foregroundStyle(Palette.muted)
                Text(title).font(.system(size: 15, weight: .medium)).foregroundStyle(Palette.primary)
            }
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 2) {
                Text(trailingCaption).font(.system(size: 11)).foregroundStyle(Palette.muted)
                Text(trailing).font(.system(size: 15)).foregroundStyle(Palette.primary).monospacedDigit()
            }
        }
        .lineLimit(1)
    }
}

struct SurfaceButtonStyle: ButtonStyle {
    enum Tone { case primary, secondary, raised, plain }

    var tone: Tone = .secondary

    func makeBody(configuration: Configuration) -> some View {
        Surface(configuration: configuration, tone: tone)
    }

    private struct Surface: View {
        let configuration: Configuration
        let tone: Tone
        @State private var hovering = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
            configuration.label
                .background(shape.fill(fill(pressed: configuration.isPressed)))
                .contentShape(shape)
                .onHover { hovering = $0 }
                .animation(configuration.isPressed ? nil : .easeOut(duration: 0.15), value: configuration.isPressed)
                .animation(.easeOut(duration: 0.15), value: hovering)
        }

        private func fill(pressed: Bool) -> Color {
            switch tone {
            case .primary: return pressed ? Palette.accent.opacity(0.72) : (hovering ? Palette.accent.opacity(0.86) : Palette.accent)
            case .secondary: return pressed ? Palette.surfacePressed : (hovering ? Palette.surfaceHover : Palette.surface)
            case .raised: return pressed ? Palette.surfacePressed : (hovering ? Color(white: 0.25) : Palette.surfaceHover)
            case .plain: return pressed ? Palette.surfacePressed : (hovering ? Palette.surface : .clear)
            }
        }
    }
}

struct IslandButton: View {
    let title: String
    var style: SurfaceButtonStyle.Tone = .secondary
    var inset: CGFloat = 16
    var height: CGFloat = 36
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
                .padding(.horizontal, inset)
                .frame(height: height)
                .foregroundStyle(style == .primary ? Color.black : (style == .plain ? Palette.secondary : Palette.primary))
        }
        .buttonStyle(SurfaceButtonStyle(tone: style))
    }
}

struct RequestView: View {
    @ObservedObject var model: IslandModel
    let request: PendingRequest
    let queued: Int

    private var requestCaption: String {
        var parts: [String] = []
        if let host = request.host, let name = AppIcon.name(of: host) { parts.append(name) }
        parts.append(request.agent.title)
        if queued > 0 { parts.append("ещё \(queued) в очереди") }
        return parts.joined(separator: ", ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Header(
                    icon: request.host ?? request.agent.bundleID,
                    caption: requestCaption,
                    title: request.project,
                    trailingCaption: "Ждёт",
                    trailing: clock(context.date.timeIntervalSince(request.createdAt))
                )
            }
            switch request.kind {
            case .permission(let tool, let summary, let canAlways):
                PermissionBody(tool: tool, summary: summary, canAlways: canAlways) { reply in
                    model.resolve(request.id, with: reply)
                }
            case .questions(let questions):
                QuestionsBody(questions: questions) { reply in
                    model.resolve(request.id, with: reply)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 20)
    }
}

private struct PermissionBody: View {
    let tool: String
    let summary: String
    let canAlways: Bool
    let reply: (HookReply) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text(tool).font(.system(size: 11)).foregroundStyle(Palette.muted)
                Text(summary)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(Palette.primary)
                    .lineLimit(3)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 8) {
                IslandButton(title: "Запретить") { reply(.deny(nil)) }
                IslandButton(title: "В терминале", style: .plain) { reply(.passThrough) }
                Spacer(minLength: 0)
                if canAlways { IslandButton(title: "Всегда") { reply(.allowAlways) } }
                IslandButton(title: "Разрешить", style: .primary) { reply(.allow) }
            }
        }
    }
}

private struct QuestionsBody: View {
    let questions: [Question]
    let reply: (HookReply) -> Void
    @State private var index = 0
    @State private var answers: [String: String] = [:]
    @State private var picked: Set<String> = []

    var body: some View {
        let question = questions[index]
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(question.text).font(.system(size: 15, weight: .medium)).foregroundStyle(Palette.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 12)
                if questions.count > 1 {
                    Text("\(index + 1) из \(questions.count)").font(.system(size: 11)).foregroundStyle(Palette.muted).monospacedDigit()
                }
            }
            VStack(spacing: 8) {
                ForEach(question.options, id: \.label) { option in
                    OptionRow(option: option, selected: picked.contains(option.label), multi: question.multiSelect) {
                        if question.multiSelect {
                            if picked.contains(option.label) { picked.remove(option.label) } else { picked.insert(option.label) }
                        } else {
                            commit(question, [option.label])
                        }
                    }
                }
            }
            HStack(spacing: 8) {
                IslandButton(title: "В терминале", style: .plain) { reply(.passThrough) }
                Spacer(minLength: 0)
                if question.multiSelect {
                    IslandButton(title: "Ответить", style: .primary) {
                        commit(question, question.options.map(\.label).filter(picked.contains))
                    }
                    .disabled(picked.isEmpty)
                    .opacity(picked.isEmpty ? 0.4 : 1)
                }
            }
        }
    }

    private func commit(_ question: Question, _ labels: [String]) {
        answers[question.text] = labels.joined(separator: ", ")
        picked = []
        if index + 1 < questions.count {
            index += 1
        } else {
            reply(.answer(answers))
        }
    }
}

private struct OptionRow: View {
    let option: Question.Option
    let selected: Bool
    let multi: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(option.label).font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.primary)
                    if let detail = option.detail, !detail.isEmpty {
                        Text(detail).font(.system(size: 11)).foregroundStyle(Palette.muted).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if multi {
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Palette.accent)
                        .opacity(selected ? 1 : 0)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(SurfaceButtonStyle())
    }
}

struct HubView: View {
    @ObservedObject var model: IslandModel
    let notch: NotchMetrics

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TabsBand(selection: $model.hubTab, notch: notch)
            ZStack(alignment: .topLeading) {
                page(model.hubTab)
                    .id(model.hubTab)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .transition(.islandContent)
            }
            .animation(.spring(response: 0.5, dampingFraction: 1), value: model.hubTab)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 20)
    }

    @ViewBuilder
    private func page(_ tab: HubTab) -> some View {
        switch tab {
        case .main: MainTab(model: model)
        case .agents: AgentsTab(model: model)
        case .calendar: CalendarTab(model: model)
        case .clipboard: ClipboardTab(model: model)
        case .shortcuts: ShortcutsTab(model: model)
        case .devices: DevicesTab(model: model)
        }
    }
}

private struct MainTab: View {
    @ObservedObject var model: IslandModel

    var body: some View {
        VStack(spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                MusicCard(music: model.music)
                    .frame(width: 236)
                LimitsCard(usage: model.usage)
            }
            HStack(alignment: .top, spacing: 12) {
                ScreenTile(model: model)
                VoiceTile(model: model)
                TimerTile(model: model)
            }
            if let notice = model.notice {
                Text(notice).font(.system(size: 11)).foregroundStyle(Palette.record).frame(maxWidth: .infinity, alignment: .leading)
            }
            if !model.shelf.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Полка")
                        Spacer(minLength: 8)
                        Text("Перетащите файл, чтобы забрать").lineLimit(1)
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.muted)
                    ShelfRow(model: model)
                }
            }
        }
    }
}

private struct MusicCard: View {
    let music: NowPlaying?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Artwork(image: music?.artwork, size: 64, radius: 14)
                    .overlay(alignment: .bottomTrailing) {
                        if let source = music?.sourceBundleID {
                            AppIcon(bundleID: source, fallback: "", size: 22)
                                .shadow(color: .black.opacity(0.45), radius: 3, y: 1)
                                .offset(x: 6, y: 6)
                        }
                    }
                VStack(alignment: .leading, spacing: 2) {
                    Text(music?.title ?? "Ничего не играет").font(.system(size: 15, weight: .medium)).foregroundStyle(Palette.primary)
                    Text(music.map { $0.artist.isEmpty ? AppIcon.name(of: $0.sourceBundleID) ?? "" : $0.artist } ?? "Музыка появится здесь")
                        .font(.system(size: 13)).foregroundStyle(Palette.secondary)
                }
                .lineLimit(1)
            }
            if let music {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let elapsed = music.playing ? music.elapsed + context.date.timeIntervalSince(music.elapsedAt) : music.elapsed
                    VStack(spacing: 8) {
                        LevelBarWide(value: music.duration > 0 ? elapsed / music.duration : 0)
                        HStack {
                            Text(clock(elapsed))
                            Spacer()
                            Text(clock(max(0, music.duration - elapsed)))
                        }
                        .font(.system(size: 11)).foregroundStyle(Palette.muted).monospacedDigit()
                    }
                }
                HStack(spacing: 28) {
                    MediaKey(symbol: "backward.fill", command: "previous-track")
                    MediaKey(symbol: music.playing ? "pause.fill" : "play.fill", command: "toggle-play-pause", size: 20)
                    MediaKey(symbol: "forward.fill", command: "next-track")
                }
                .frame(maxWidth: .infinity)
            }
        }
    }
}

private struct LevelBarWide: View {
    let value: Double

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.track)
                Capsule().fill(Palette.secondary).frame(width: proxy.size.width * max(0, min(1, value)))
            }
        }
        .frame(height: 3)
    }
}

private struct MediaKey: View {
    let symbol: String
    let command: String
    var size: CGFloat = 16
    @State private var hovering = false

    var body: some View {
        Button { MediaWatcher.send(command) } label: {
            Image(systemName: symbol)
                .font(.system(size: size))
                .frame(width: 32, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(MediaKeyStyle(hovering: hovering))
        .onHover { hovering = $0 }
    }
}

private struct LimitsCard: View {
    let usage: Usage

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Claude, лимит за 5 часов").font(.system(size: 11)).foregroundStyle(Palette.muted)
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(usage.fiveHour.map { "\(Int($0.percent.rounded()))%" } ?? "нет данных")
                            .font(.system(size: usage.fiveHour == nil ? 15 : 34, weight: .regular))
                            .foregroundStyle(usage.fiveHour == nil ? Palette.secondary : Palette.primary)
                            .monospacedDigit()
                        if let reset = usage.fiveHour?.resetsAt {
                            Text("сброс в \(reset.formatted(date: .omitted, time: .shortened))")
                                .font(.system(size: 11)).foregroundStyle(Palette.muted)
                        }
                    }
                }
                Spacer(minLength: 12)
                VStack(alignment: .trailing, spacing: 2) {
                    Text("Неделя").font(.system(size: 11)).foregroundStyle(Palette.muted)
                    Text(usage.week.map { "\(Int($0.percent.rounded()))%" } ?? "нет данных")
                        .font(.system(size: 15)).foregroundStyle(usage.week == nil ? Palette.secondary : Palette.primary).monospacedDigit()
                }
            }
            DayChart(days: usage.days)
        }
    }
}

private struct DayChart: View {
    let days: [DayTokens]

    var body: some View {
        let peak = max(1, days.map(\.tokens).max() ?? 1)
        let today = Calendar.current.startOfDay(for: Date())
        VStack(spacing: 8) {
        HStack {
            Text("Токены Claude Code по дням")
            Spacer(minLength: 8)
            Text(days.isEmpty ? "Считаю" : "Сегодня \(compactCount(days.last?.tokens ?? 0))").monospacedDigit()
        }
        .font(.system(size: 11))
        .foregroundStyle(Palette.muted)
        .lineLimit(1)
        HStack(alignment: .bottom, spacing: 4) {
            ForEach(days.isEmpty ? placeholderDays : days) { day in
                VStack(spacing: 4) {
                    GeometryReader { proxy in
                        ZStack(alignment: .bottom) {
                            Capsule().fill(Palette.track)
                            Capsule()
                                .fill(day.day == today ? Palette.accent : Color.white.opacity(0.32))
                                .frame(height: max(day.tokens > 0 ? 4 : 0, proxy.size.height * CGFloat(day.tokens) / CGFloat(peak)))
                        }
                    }
                    .frame(width: 8)
                    Text(weekdayLetter(day.day))
                        .font(.system(size: 10))
                        .foregroundStyle(day.day == today ? Palette.primary : Palette.muted)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .frame(height: 64)
        }
    }

    private var placeholderDays: [DayTokens] {
        let today = Calendar.current.startOfDay(for: Date())
        return (0..<14).compactMap { Calendar.current.date(byAdding: .day, value: $0 - 13, to: today).map { DayTokens(day: $0, tokens: 0) } }
    }

    private func weekdayLetter(_ date: Date) -> String {
        ["Вс", "Пн", "Вт", "Ср", "Чт", "Пт", "Сб"][Calendar.current.component(.weekday, from: date) - 1]
    }

    private func compactCount(_ tokens: Int) -> String {
        if tokens >= 1_000_000 { return String(format: "%.1f млн", Double(tokens) / 1_000_000).replacingOccurrences(of: ".", with: ",") }
        if tokens >= 1_000 { return "\(tokens / 1_000) тыс." }
        return "\(tokens)"
    }
}

private struct TimerRow: View {
    @ObservedObject var model: IslandModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(model.timer == nil ? "Таймер" : "Таймер идёт")
                .font(.system(size: 11))
                .foregroundStyle(Palette.muted)
            controls
        }
    }

    private var controls: some View {
        HStack(spacing: 8) {
            if let timer = model.timer {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    HStack(spacing: 8) {
                        Ring(progress: timer.remaining(at: context.date) / timer.total, size: 20, line: 3)
                        Text(clock(timer.remaining(at: context.date)))
                            .font(.system(size: 15)).foregroundStyle(Palette.primary).monospacedDigit()
                    }
                }
                Spacer(minLength: 0)
                IslandButton(title: "Стоп") { model.timer = nil }
            } else {
                ForEach([5, 15, 25], id: \.self) { minutes in
                    IslandButton(title: "\(minutes) мин", inset: 12) { model.startTimer(minutes: minutes) }
                }
            }
        }
    }
}

private struct AgentsRow: View {
    let sessions: [AgentSession]

    var body: some View {
        let working = sessions.filter { if case .working = $0.phase { return true } else { return false } }
        let waiting = sessions.filter { $0.phase == .waiting }
        HStack(spacing: 8) {
            AppIcon(bundleID: AppIcon.claude, fallback: "", size: 20)
            Text("Claude Code").font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.primary)
            Text(status(working: working.count, waiting: waiting.count, total: sessions.count))
                .font(.system(size: 13)).foregroundStyle(Palette.secondary)
            Spacer(minLength: 0)
            if let project = (waiting.first ?? working.first)?.project {
                Text(project).font(.system(size: 13)).foregroundStyle(Palette.muted)
            }
        }
        .lineLimit(1)
        .frame(height: 36)
    }

    private func status(working: Int, waiting: Int, total: Int) -> String {
        if waiting > 0 { return "ждёт ответа" }
        if working > 0 { return "работает: \(working)" }
        if total > 0 { return "сессий: \(total)" }
        return "нет сессий"
    }
}

func clock(_ seconds: TimeInterval) -> String {
    let total = max(0, Int(seconds.rounded(.down)))
    let hours = total / 3600, minutes = total % 3600 / 60, secs = total % 60
    return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, secs) : String(format: "%d:%02d", minutes, secs)
}

struct AppIcon: View {
    static let claude = "com.anthropic.claudefordesktop"
    private static var cache: [String: CGImage] = [:]

    let bundleID: String
    let fallback: String
    let size: CGFloat

    var body: some View {
        if let image = Self.image(for: bundleID) {
            Image(decorative: image, scale: 1)
                .resizable()
                .interpolation(.high)
                .frame(width: size * 1024 / 824, height: size * 1024 / 824)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.23, style: .continuous))
        } else if !fallback.isEmpty {
            Text(fallback)
        }
    }

    static func image(for bundleID: String) -> CGImage? {
        if let cached = cache[bundleID] { return cached }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID),
              let context = CGContext(data: nil, width: 256, height: 256, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        icon.draw(in: CGRect(x: 0, y: 0, width: 256, height: 256))
        NSGraphicsContext.restoreGraphicsState()
        let image = context.makeImage()
        cache[bundleID] = image
        return image
    }

    static func name(of bundleID: String?) -> String? {
        guard let bundleID, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }
}

private struct MediaKeyStyle: ButtonStyle {
    let hovering: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(Palette.primary.opacity(configuration.isPressed ? 0.5 : (hovering ? 1 : 0.85)))
    }
}

struct DropView: View {
    @ObservedObject var model: IslandModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(spacing: 8) {
                Image(systemName: "tray.and.arrow.down")
                    .font(.system(size: 22))
                    .foregroundStyle(Palette.accent)
                Text("Отпустите, чтобы положить на полку")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Palette.primary)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 112)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Palette.surface))
            if !model.shelf.isEmpty { ShelfRow(model: model) }
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 20)
    }
}

struct ShelfRow: View {
    @ObservedObject var model: IslandModel

    var body: some View {
        Group {
            if Snapshots.active {
                items.frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    items.scrollTargetLayout()
                }
                .scrollTargetBehavior(.viewAligned)
            }
        }
        .frame(height: 56)
    }

    private var items: some View {
        HStack(spacing: 8) {
            ForEach(model.shelf, id: \.self) { url in
                ShelfItem(url: url, image: model.thumbnails[url]) { model.reloadShelf() }
            }
        }
    }
}

private struct ShelfItem: View {
    let url: URL
    let image: NSImage?
    let changed: () -> Void

    var body: some View {
        let height: CGFloat = 56
        Group {
            if let image {
                Image(nsImage: image).resizable().interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(height: height)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            } else {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable()
                    .frame(width: height, height: height)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { NSWorkspace.shared.open(url) }
        .modifier(ShelfActions(url: url, changed: changed))
    }
}

private struct ShelfActions: ViewModifier {
    let url: URL
    let changed: () -> Void

    func body(content: Content) -> some View {
        if Snapshots.active {
            content
        } else {
            content
                .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
                .contextMenu {
                    Button("Открыть") { NSWorkspace.shared.open(url) }
                    Button("Показать в Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    Button("Убрать с полки") {
                        Shelf.remove(url)
                        changed()
                    }
                }
                .help(url.lastPathComponent)
        }
    }
}

private struct ShelfDrop: ViewModifier {
    let model: IslandModel

    func body(content: Content) -> some View {
        if Snapshots.active {
            content
        } else {
            content.onDrop(of: Shelf.acceptedTypes, isTargeted: nil) { [model] providers in
                Shelf.accept(providers) {
                    MainActor.assumeIsolated {
                        model.dropTargeting = false
                        model.reloadShelf()
                    }
                }
                return true
            }
        }
    }
}

extension AnyTransition {
    static let islandContent = AnyTransition.asymmetric(
        insertion: .opacity.animation(.easeOut(duration: 0.28).delay(0.14)),
        removal: .opacity.animation(.easeIn(duration: 0.12))
    )
}

private struct TabsBand: View {
    @Binding var selection: HubTab
    let notch: NotchMetrics
    @Namespace private var plate

    var body: some View {
        let tabs = HubTab.allCases
        HStack(spacing: 0) {
            group(Array(tabs.prefix(3))).frame(maxWidth: .infinity, alignment: .leading)
            Color.clear.frame(width: notch.width)
            group(Array(tabs.suffix(3))).frame(maxWidth: .infinity, alignment: .trailing)
        }
        .frame(height: notch.height)
    }

    private func group(_ tabs: [HubTab]) -> some View {
        HStack(spacing: 2) {
            ForEach(tabs) { tab in
                TabButton(title: tab.title, selected: selection == tab, plate: plate) {
                    withAnimation(.spring(response: 0.35, dampingFraction: 1)) { selection = tab }
                }
            }
        }
    }
}

private struct TabButton: View {
    let title: String
    let selected: Bool
    let plate: Namespace.ID
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(selected ? Palette.primary : (hovering ? Palette.secondary : Palette.muted))
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background {
                    if selected {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.white.opacity(0.14))
                            .matchedGeometryEffect(id: "plate", in: plate)
                    } else if hovering {
                        RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.06))
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
    }
}

private struct Caption: View {
    let text: String
    var trailing: String? = nil

    var body: some View {
        HStack {
            Text(text)
            Spacer(minLength: 8)
            if let trailing { Text(trailing) }
        }
        .font(.system(size: 11))
        .foregroundStyle(Palette.muted)
        .lineLimit(1)
    }
}

private struct EmptyNote: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(Palette.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct AgentsTab: View {
    @ObservedObject var model: IslandModel

    var body: some View {
        HStack(alignment: .top, spacing: 32) {
            VStack(alignment: .leading, spacing: 16) {
                ForEach(model.hostGroups, id: \.self) { group in
                    let sessions = model.sessions.values.filter { $0.group == group }.sorted { $0.lastEvent > $1.lastEvent }
                    if sessions.isEmpty {
                        HStack(spacing: 8) {
                            AppIcon(bundleID: group, fallback: "", size: 20)
                            Text(AppIcon.name(of: group) ?? group).font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.primary)
                            Text("нет активных сессий").font(.system(size: 13)).foregroundStyle(Palette.muted)
                        }
                    } else {
                        AgentBlock(group: group, sessions: sessions)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 16) {
                Caption(text: "Лимиты Claude")
                LimitMeter(title: "5 часов", window: model.usage.fiveHour, lead: true)
                LimitMeter(title: "Неделя", window: model.usage.week, lead: false)
            }
            .frame(width: 200)
        }
    }
}

private struct AgentBlock: View {
    let group: String
    let sessions: [AgentSession]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                AppIcon(bundleID: group, fallback: "", size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(AppIcon.name(of: group) ?? group).font(.system(size: 11)).foregroundStyle(Palette.muted)
                    Text(summary).font(.system(size: 15, weight: .medium)).foregroundStyle(Palette.primary)
                }
            }
            ForEach(sessions.prefix(4)) { session in
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        AppIcon(bundleID: session.agent.bundleID, fallback: "", size: 14)
                            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4.5 }
                        Text(session.project).foregroundStyle(Palette.primary)
                        if let tool = session.lastTool, session.phase != .waiting {
                            Text(toolLabel(tool)).foregroundStyle(Palette.muted)
                        }
                        Spacer(minLength: 8)
                        Text(state(session, now: context.date))
                            .foregroundStyle(session.phase == .waiting ? Palette.accent : Palette.secondary)
                            .monospacedDigit()
                    }
                    .font(.system(size: 13))
                    .lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var summary: String {
        let waiting = sessions.filter { $0.phase == .waiting }.count
        let working = sessions.filter { if case .working = $0.phase { return true } else { return false } }.count
        if waiting > 0 { return "Ждёт ответа: \(waiting)" }
        if working > 0 { return "\(working) \(plural(working, "сессия", "сессии", "сессий")) в работе" }
        if !sessions.isEmpty { return "\(sessions.count) \(plural(sessions.count, "сессия", "сессии", "сессий")), все свободны" }
        return "Нет активных сессий"
    }

    private func toolLabel(_ tool: String) -> String {
        guard tool.hasPrefix("mcp__") else { return tool }
        let name = tool.components(separatedBy: "__").last ?? tool
        return name.replacingOccurrences(of: "_", with: " ")
    }

    private func state(_ session: AgentSession, now: Date) -> String {
        switch session.phase {
        case .working(let since): return clock(now.timeIntervalSince(since))
        case .waiting: return "Ждёт ответа"
        case .idle(let since): return "Свободен \(Int(now.timeIntervalSince(since) / 60)) мин"
        }
    }
}

private struct LimitMeter: View {
    let title: String
    let window: Usage.Window?
    let lead: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(window.map { "\(Int($0.percent.rounded()))%" } ?? "нет данных")
                    .font(.system(size: window == nil ? 15 : 28))
                    .foregroundStyle(window == nil ? Palette.secondary : Palette.primary)
                    .monospacedDigit()
                Spacer(minLength: 8)
                Text(caption).font(.system(size: 11)).foregroundStyle(Palette.muted).lineLimit(1).fixedSize()
            }
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Palette.track)
                    Capsule()
                        .fill(lead ? Palette.accent : Color.white.opacity(0.45))
                        .frame(width: proxy.size.width * min(1, (window?.percent ?? 0) / 100))
                }
            }
            .frame(height: 4)
        }
    }

    private var caption: String {
        guard let reset = window?.resetsAt else { return title }
        let russian = Locale(identifier: "ru_RU")
        let style: Date.FormatStyle = reset.timeIntervalSinceNow < 86_400
            ? .dateTime.hour().minute().locale(russian)
            : .dateTime.weekday(.abbreviated).hour().minute().locale(russian)
        return "\(title), сброс \(reset.formatted(style))"
    }
}

func plural(_ n: Int, _ one: String, _ few: String, _ many: String) -> String {
    let tail = n % 100
    if (11...14).contains(tail) { return many }
    switch n % 10 {
    case 1: return one
    case 2...4: return few
    default: return many
    }
}

private struct CalendarTab: View {
    @ObservedObject var model: IslandModel

    var body: some View {
        switch model.calendar.access {
        case .denied:
            VStack(alignment: .leading, spacing: 12) {
                EmptyNote(text: "Нет доступа к Календарю и Напоминаниям")
                IslandButton(title: "Открыть настройки") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")!)
                }
            }
        case .unknown:
            EmptyNote(text: "Загружаю календарь")
        case .granted:
            HStack(alignment: .top, spacing: 20) {
                CalendarPage(date: Date(), todayCount: model.calendar.events.filter { Calendar.current.isDateInToday($0.start) }.count)
                VStack(alignment: .leading, spacing: 16) {
                    WeekStrip(date: Date())
                    HStack(alignment: .top, spacing: 20) {
                        VStack(alignment: .leading, spacing: 10) {
                            if model.calendar.events.isEmpty { EmptyNote(text: "Сегодня и завтра свободно") }
                            ForEach(model.calendar.events.prefix(3)) { event in EventRow(event: event) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        if !model.calendar.reminders.isEmpty {
                            VStack(alignment: .leading, spacing: 10) {
                                ForEach(model.calendar.reminders.prefix(3)) { reminder in
                                    Button { Sections.complete(reminder, model: model) } label: {
                                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                                            Image(systemName: "circle").foregroundStyle(Palette.muted)
                                                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4.5 }
                                            Text(reminder.title).foregroundStyle(Palette.primary)
                                            Spacer(minLength: 0)
                                        }
                                        .font(.system(size: 13))
                                        .lineLimit(1)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .help("Отметить выполненным")
                                }
                            }
                            .frame(width: 180, alignment: .leading)
                        }
                    }
                }
            }
        }
    }
}

private struct CalendarPage: View {
    let date: Date
    let todayCount: Int
    private static let russian = Locale(identifier: "ru_RU")

    var body: some View {
        VStack(spacing: 0) {
            Text(date.formatted(.dateTime.weekday(.wide).locale(Self.russian)).capitalized)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 28)
                .background(Palette.record)
            Text(date.formatted(.dateTime.day().locale(Self.russian)))
                .font(.system(size: 52, weight: .regular))
                .foregroundStyle(.black)
                .frame(maxHeight: .infinity)
            Text(todayCount == 0 ? "событий нет" : "\(todayCount) \(plural(todayCount, "событие", "события", "событий"))")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.black.opacity(0.5))
                .padding(.bottom, 12)
        }
        .frame(width: 120, height: 136)
        .background(Color(white: 0.97))
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

private struct WeekStrip: View {
    let date: Date

    var body: some View {
        let calendar = Calendar(identifier: .iso8601)
        let start = calendar.dateInterval(of: .weekOfYear, for: date)?.start ?? date
        HStack(spacing: 0) {
            ForEach(0..<7, id: \.self) { offset in
                let day = calendar.date(byAdding: .day, value: offset, to: start) ?? date
                let today = calendar.isDate(day, inSameDayAs: date)
                VStack(spacing: 4) {
                    Text(["Пн", "Вт", "Ср", "Чт", "Пт", "Сб", "Вс"][offset])
                        .font(.system(size: 11))
                        .foregroundStyle(today ? Palette.record : Palette.muted)
                    Text("\(calendar.component(.day, from: day))")
                        .font(.system(size: 17, weight: today ? .semibold : .regular))
                        .foregroundStyle(today ? Palette.record : (day < date ? Palette.muted : Palette.primary))
                        .monospacedDigit()
                }
                .frame(maxWidth: .infinity)
            }
        }
    }
}

private struct EventRow: View {
    let event: CalendarSnapshot.Event

    var body: some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(event.color.map(Color.init(cgColor:)) ?? Palette.accent)
                .frame(width: 3, height: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(event.title).font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.primary)
                Text(span).font(.system(size: 11)).foregroundStyle(Palette.muted).monospacedDigit()
            }
            .lineLimit(1)
        }
    }

    private var span: String {
        let day = Calendar.current.isDateInToday(event.start) ? "" : "Завтра, "
        if event.allDay { return day + "весь день" }
        let time = Date.FormatStyle.dateTime.hour().minute().locale(Locale(identifier: "ru_RU"))
        return "\(day)\(event.start.formatted(time))-\(event.end.formatted(time))"
    }
}

private struct ClipboardTab: View {
    @ObservedObject var model: IslandModel
    @State private var copied: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Caption(text: copied == nil ? "Нажмите, чтобы скопировать снова" : "Скопировано")
                if !model.clips.isEmpty {
                    TextAction(title: "Очистить") { model.clips.removeAll() }
                }
            }
            if model.clips.isEmpty {
                EmptyNote(text: "Скопируйте текст или картинку, они появятся здесь")
            } else {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    ForEach(model.clips.prefix(6)) { item in
                        Button {
                            Sections.clipboard.copy(item, model: model)
                            copied = item.id
                            Task { try? await Task.sleep(for: .seconds(1.5)); if copied == item.id { copied = nil } }
                        } label: {
                            clip(item)
                                .padding(.horizontal, 12)
                                .frame(maxWidth: .infinity, minHeight: 48, maxHeight: 48, alignment: .leading)
                        }
                        .buttonStyle(SurfaceButtonStyle())
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func clip(_ item: ClipItem) -> some View {
        switch item.content {
        case .text(let text):
            Text(text.trimmingCharacters(in: .whitespacesAndNewlines))
                .font(.system(size: 12))
                .foregroundStyle(Palette.primary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
        case .image(let image):
            HStack(spacing: 8) {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit).frame(height: 32)
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                Text(verbatim: "Картинка \(Int(image.size.width))×\(Int(image.size.height))")
                    .font(.system(size: 12)).foregroundStyle(Palette.secondary).monospacedDigit()
            }
        }
    }
}

private struct ShortcutsTab: View {
    @ObservedObject var model: IslandModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Caption(text: model.runningShortcut.map { "Выполняется: \($0)" } ?? "Нажмите, чтобы запустить")
                TextAction(title: "Открыть Быстрые команды") {
                    NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Shortcuts.app"))
                }
            }
            if model.shortcutNames.isEmpty {
                EmptyNote(text: "Команд пока нет")
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                    ForEach(model.shortcutNames.prefix(8), id: \.self) { name in
                        Button { Sections.runShortcut(name, model: model) } label: {
                            VStack(spacing: 8) {
                                ShortcutGlyph(name: name)
                                Text(name)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(model.runningShortcut == name ? Palette.accent : Palette.primary)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 8)
                            .frame(maxWidth: .infinity, minHeight: 84, maxHeight: 84)
                        }
                        .buttonStyle(SurfaceButtonStyle())
                    }
                }
            }
        }
    }
}

private struct DevicesTab: View {
    @ObservedObject var model: IslandModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let battery = model.battery {
                DeviceRow(symbol: "laptopcomputer", name: "MacBook", note: battery.charging ? "заряжается" : (battery.onAC ? "от сети" : nil), parts: [("", battery.percent)])
            }
            AwakeRow(model: model)
            ForEach(model.devices) { device in
                DeviceRow(symbol: device.symbol, name: device.name, note: nil, parts: device.parts)
            }
            if model.devices.isEmpty {
                EmptyNote(text: "AirPods и другие устройства появятся здесь, когда подключатся")
            }
        }
    }
}

private struct DeviceRow: View {
    let symbol: String
    let name: String
    let note: String?
    let parts: [(label: String, percent: Int)]

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 16)).foregroundStyle(Palette.primary).frame(width: 24)
            Text(name).font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.primary)
            if let note { Text(note).font(.system(size: 13)).foregroundStyle(Palette.muted) }
            Spacer(minLength: 8)
            ForEach(parts.indices, id: \.self) { index in
                HStack(spacing: 6) {
                    if !parts[index].label.isEmpty {
                        Text(parts[index].label).font(.system(size: 11)).foregroundStyle(Palette.muted)
                    }
                    Ring(progress: Double(parts[index].percent) / 100)
                    Text("\(parts[index].percent)%").font(.system(size: 13)).foregroundStyle(Palette.secondary).monospacedDigit()
                }
            }
        }
        .lineLimit(1)
        .frame(height: 28)
    }
}

private struct TextAction: View {
    let title: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(hovering ? Palette.primary : Palette.secondary)
                .contentShape(Rectangle())
        }
        .buttonStyle(MediaKeyStyle(hovering: false))
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
    }
}

private struct ShortcutGlyph: View {
    let name: String

    var body: some View {
        switch ShortcutGlyph.source(for: name) {
        case .app(let bundle):
            AppIcon(bundleID: bundle, fallback: "", size: 32)
        case .symbol(let symbol, let color):
            Image(systemName: symbol)
                .font(.system(size: 28))
                .foregroundStyle(color)
                .frame(width: 32, height: 32)
        }
    }

    enum Source {
        case app(String)
        case symbol(String, Color)
    }

    private static let brandColors: [String: Color] = ["shazam": Color(red: 0.0, green: 0.53, blue: 1.0)]

    static func source(for name: String) -> Source {
        for folder in ["/Applications", "/System/Applications"] {
            if let bundle = Bundle(path: "\(folder)/\(name).app")?.bundleIdentifier { return .app(bundle) }
        }
        let base = name.lowercased().replacingOccurrences(of: " ", with: "")
        for candidate in ["\(base).logo.fill", "\(base).logo"] where NSImage(systemSymbolName: candidate, accessibilityDescription: nil) != nil {
            return .symbol(candidate, brandColors[base] ?? Palette.primary)
        }
        return .app("com.apple.shortcuts")
    }
}

struct Waveform: View {
    let levels: [Float]
    var color: Color = Palette.secondary
    var bar: CGFloat = 3
    var height: CGFloat = 44

    var body: some View {
        HStack(alignment: .center, spacing: bar) {
            ForEach(levels.indices, id: \.self) { index in
                Capsule()
                    .fill(color)
                    .frame(width: bar, height: max(bar, height * CGFloat(levels[index])))
            }
        }
        .frame(height: height)
        .animation(.easeOut(duration: 0.08), value: levels)
    }
}

private struct TileLabel: View {
    let title: String
    let detail: String
    var detailColor: Color = Palette.muted

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.primary)
            Text(detail).font(.system(size: 11)).foregroundStyle(detailColor).monospacedDigit()
        }
        .lineLimit(1)
    }
}

private struct MiniScreen: View {
    let recording: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        ZStack(alignment: .top) {
            MeshGradient(width: 3, height: 3, points: [
                [0, 0], [0.5, 0], [1, 0],
                [0, 0.5], [0.6, 0.45], [1, 0.5],
                [0, 1], [0.5, 1], [1, 1],
            ], colors: [
                Color(red: 0.16, green: 0.22, blue: 0.55), Color(red: 0.32, green: 0.24, blue: 0.7), Color(red: 0.12, green: 0.46, blue: 0.78),
                Color(red: 0.08, green: 0.5, blue: 0.62), Color(red: 0.42, green: 0.36, blue: 0.86), Color(red: 0.86, green: 0.42, blue: 0.62),
                Color(red: 0.05, green: 0.32, blue: 0.4), Color(red: 0.2, green: 0.62, blue: 0.6), Color(red: 0.95, green: 0.62, blue: 0.48),
            ])
            Rectangle().fill(Color.white.opacity(0.22)).frame(height: 5)
            UnevenRoundedRectangle(bottomLeadingRadius: 3, bottomTrailingRadius: 3).fill(Color.black).frame(width: 18, height: 5)
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(recording ? Palette.record : Color.white.opacity(0.12), lineWidth: recording ? 2 : 1))
        .frame(width: 72, height: 46)
    }
}

private struct ScreenTile: View {
    @ObservedObject var model: IslandModel

    var body: some View {
        Button { ScreenRecorder.shared.toggle(model: model) } label: {
            VStack(alignment: .leading, spacing: 12) {
                MiniScreen(recording: model.screenRecordingSince != nil)
                if let since = model.screenRecordingSince {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        TileLabel(title: "Остановить", detail: "Запись \(clock(context.date.timeIntervalSince(since)))", detailColor: Palette.record)
                    }
                } else {
                    TileLabel(title: "Запись экрана", detail: "Весь экран на полку")
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 116, maxHeight: 116, alignment: .topLeading)
        }
        .buttonStyle(SurfaceButtonStyle())
    }
}

private struct VoiceTile: View {
    @ObservedObject var model: IslandModel

    var body: some View {
        let recording = model.voiceSince != nil
        Button { VoiceRecorder.shared.toggle(model: model) } label: {
            VStack(alignment: .leading, spacing: 12) {
                Waveform(
                    levels: recording ? model.voiceLevels.suffix(14).map { $0 } : VoiceTile.rest,
                    color: recording ? Palette.record : Color.white.opacity(0.35),
                    bar: 3,
                    height: 46
                )
                .frame(height: 46)
                if let since = model.voiceSince {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        TileLabel(title: "Сохранить", detail: "Запись \(clock(context.date.timeIntervalSince(since)))", detailColor: Palette.record)
                    }
                } else {
                    TileLabel(title: "Диктофон", detail: "Голос на полку")
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 116, maxHeight: 116, alignment: .topLeading)
        }
        .buttonStyle(SurfaceButtonStyle())
    }

    static let rest: [Float] = [0.18, 0.32, 0.52, 0.3, 0.7, 0.44, 0.9, 0.5, 0.64, 0.3, 0.5, 0.24, 0.4, 0.18]
}

private struct TimerTile: View {
    @ObservedObject var model: IslandModel

    var body: some View {
        Group {
            if let timer = model.timer {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    HStack(alignment: .center, spacing: 8) {
                        RoundGlyphButton(symbol: timer.isPaused ? "play.fill" : "pause.fill", tint: Palette.timer) {
                            model.timer?.togglePause()
                        }
                        RoundGlyphButton(symbol: "xmark", tint: Color.white) { model.timer = nil }
                        Spacer(minLength: 4)
                        VStack(alignment: .trailing, spacing: 0) {
                            Text(timer.isPaused ? "Пауза" : "Таймер").font(.system(size: 11, weight: .medium))
                            Text(clock(timer.remaining(at: context.date)))
                                .font(.system(size: 26, weight: .light))
                                .monospacedDigit()
                                .minimumScaleFactor(0.7)
                        }
                        .foregroundStyle(Palette.timer)
                        .lineLimit(1)
                    }
                    .frame(maxHeight: .infinity)
                }
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 6) {
                        Image(systemName: "timer").font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.timer)
                        Text("Таймер").font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.primary)
                    }
                    HStack(spacing: 10) {
                        ForEach([5, 15, 25], id: \.self) { minutes in
                            Button { model.startTimer(minutes: minutes) } label: {
                                VStack(spacing: 0) {
                                    Text("\(minutes)").font(.system(size: 17, weight: .semibold)).monospacedDigit()
                                    Text("мин").font(.system(size: 9, weight: .medium))
                                }
                                .foregroundStyle(Palette.timer)
                                .frame(width: 48, height: 48)
                                .background(Circle().fill(Palette.timer.opacity(0.2)))
                                .contentShape(Circle())
                            }
                            .buttonStyle(PressDimStyle())
                        }
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 116, maxHeight: 116, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.surface))
    }
}

private struct RoundGlyphButton: View {
    let symbol: String
    let tint: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 36, height: 36)
                .background(Circle().fill(tint.opacity(0.2)))
                .contentShape(Circle())
        }
        .buttonStyle(PressDimStyle())
    }
}

private struct PressDimStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.55 : 1)
            .animation(configuration.isPressed ? nil : .easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

private struct AwakeRow: View {
    @ObservedObject var model: IslandModel
    @Namespace private var plate

    private let options: [(title: String, hours: Int?)] = [("Выкл", 0), ("1 ч", 1), ("3 ч", 3), ("Всегда", nil)]

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "cup.and.saucer.fill").font(.system(size: 15)).foregroundStyle(Palette.primary).frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text("Экран не гаснет").font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.primary)
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    Text(detail(now: context.date)).font(.system(size: 11)).foregroundStyle(Palette.muted).monospacedDigit()
                }
            }
            Spacer(minLength: 8)
            HStack(spacing: 2) {
                ForEach(options.indices, id: \.self) { index in
                    let option = options[index]
                    let selected = isSelected(option.hours)
                    Button {
                        withAnimation(.spring(response: 0.35, dampingFraction: 1)) { model.keepAwake(hours: option.hours) }
                    } label: {
                        Text(option.title)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(selected ? Palette.primary : Palette.muted)
                            .padding(.horizontal, 10)
                            .frame(height: 26)
                            .background {
                                if selected {
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(Color.white.opacity(0.16))
                                        .matchedGeometryEffect(id: "awake", in: plate)
                                }
                            }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressDimStyle())
                }
            }
            .padding(2)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Palette.surface))
        }
        .frame(height: 36)
    }

    private func isSelected(_ hours: Int?) -> Bool {
        switch (model.awake, hours) {
        case (.off, 0?), (.forever, nil): return true
        case (.until(_, let chosen), let value?): return chosen == value
        default: return false
        }
    }

    private func detail(now: Date) -> String {
        switch model.awake {
        case .off: return "Mac засыпает как обычно"
        case .forever: return "Пока не выключите"
        case .until(let end, _): return "Ещё \(KeepAwake.left(end.timeIntervalSince(now), short: false))"
        }
    }
}
