import AVFoundation
import SwiftUI

extension AVPlayer {
    @MainActor
    func playMoment(_ moment: VideoMoment?) {
        if let moment {
            seek(to: CMTime(seconds: moment.seconds, preferredTimescale: 600),
                 toleranceBefore: .zero, toleranceAfter: .zero)
        }
        play()
    }
}

extension View {
    @ViewBuilder
    func videoMetadataAction() -> some View {
        let action = self.buttonStyle(.plain)
        if #available(macOS 26, iOS 26, *) {
            action.glassEffect(.regular.interactive(), in: .capsule)
        } else {
            action.background(.ultraThinMaterial, in: Capsule())
        }
    }

    @ViewBuilder
    fileprivate func playbackSurface() -> some View {
        if #available(macOS 26, iOS 26, *) {
            self.glassEffect(.regular.tint(.black.opacity(0.22)), in: .capsule)
        } else {
            self.background(.regularMaterial, in: Capsule())
        }
    }
}

/// Sample the player clock at display refresh while the controls are visible.
/// Direct manipulation owns the position during a seek. Reading media time
/// also keeps buffering, looping and playback speed changes in sync.
struct PlaybackClock<Content: View>: View {
    let player: AVPlayer
    let time: Double
    let playing: Bool
    let scrubbing: Bool
    @ViewBuilder let content: (Double) -> Content

    var body: some View {
        let running = playing && !scrubbing
        TimelineView(.animation(paused: !running)) { _ in
            let position = running ? player.currentTime().seconds : time
            content(position.isFinite ? position : time)
        }
    }
}

struct VideoPlaybackBar: View {
    let player: AVPlayer
    let scrubbing: Bool
    let moments: [VideoMoment]
    let matches: Set<Double>
    let duration: Double
    let time: Double
    let playing: Bool
    let muted: Bool
    let togglePlayback: () -> Void
    let toggleMute: (() -> Void)?
    var expand: (() -> Void)? = nil
    let seek: (Double, Bool) -> Void

    var body: some View {
        HStack(spacing: 0) {
            control(playing ? "pause.fill" : "play.fill", playing ? "Pause" : "Play", togglePlayback)
            let chapters = VideoMoment.chapters(moments, duration: duration)
            PlaybackClock(player: player, time: time, playing: playing, scrubbing: scrubbing) { position in
                VideoTimeline(moments: chapters, matches: matches, duration: duration, time: position, seek: seek)
            }
            .padding(.horizontal, 6)
            if let toggleMute {
                control(muted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                        muted ? "Unmute" : "Mute", toggleMute)
            }
            if let expand {
                control("arrow.up.left.and.arrow.down.right", "Full screen", expand)
            }
        }
        .padding(.leading, 5)
        .padding(.trailing, toggleMute == nil && expand == nil ? 18 : 5)
        .padding(.vertical, 4)
        .foregroundStyle(.white)
        .playbackSurface()
        .environment(\.colorScheme, .dark)
        .frame(maxWidth: 620)
    }

    private func control(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .hoverEffectIfAvailable()
    }
}

private extension View {
    @ViewBuilder func hoverEffectIfAvailable() -> some View {
        #if os(iOS)
        self.hoverEffect(.highlight)
        #else
        self
        #endif
    }
}

/// The chapter rail is also the seek surface. A click selects a chapter,
/// while a drag keeps the full spatial precision of a continuous scrubber.
struct VideoTimeline: View {
    let moments: [VideoMoment]
    let matches: Set<Double>
    let duration: Double
    let time: Double
    let seek: (Double, Bool) -> Void
    @State private var hoverTime: Double?
    @GestureState private var dragging = false

    private func chapter(at seconds: Double) -> VideoMoment? {
        moments.last { $0.seconds <= seconds }
    }

    private func clock(_ seconds: Double) -> String {
        let value = seconds.isFinite ? Int(max(0, seconds)) : 0
        return String(format: "%d:%02d", value / 60, value % 60)
    }

    var body: some View {
        let focus = chapter(at: dragging ? time : hoverTime ?? time)
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                if let focus {
                    if let hit = matches.filter({ $0 <= time }).max(), hit >= focus.seconds {
                        Image(systemName: "magnifyingglass").fontWeight(.semibold)
                    }
                    Text(focus.title)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 2)
                Text("\(clock(hoverTime == nil || dragging ? time : focus?.seconds ?? 0)) / \(clock(duration))")
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.8))
                    .fixedSize()
            }
            .font(.caption.weight(.medium))
            .allowsHitTesting(false)
            GeometryReader { geo in
                let width = geo.size.width
                let scale = duration > 0 ? width / duration : 0
                ZStack(alignment: .leading) {
                    ForEach(moments.indices, id: \.self) { i in
                        let moment = moments[i]
                        let end = i + 1 < moments.count ? moments[i + 1].seconds : duration
                        let span = max(0, (end - moment.seconds) * scale)
                        let gap = i + 1 < moments.count ? min(3, span * 0.2) : 0
                        let length = span - gap
                        let matched = matches.contains { $0 >= moment.seconds && $0 < end }
                        Capsule()
                            .fill(Color.white.opacity(matched ? 0.46 : 0.2))
                            .overlay(alignment: .leading) {
                                Capsule().fill(.white)
                                    .frame(width: min(length, max(0, (time - moment.seconds) * scale)))
                            }
                            .frame(width: length, height: focus == moment ? 6 : 4)
                            .offset(x: moment.seconds * scale)
                    }
                    ForEach(matches.sorted(), id: \.self) { hit in
                        Circle().fill(.white).frame(width: 3, height: 3)
                            .offset(x: hit * scale - 1.5, y: 10)
                    }
                    Capsule().fill(.white)
                        .frame(width: 5, height: dragging ? 15 : 12)
                        .offset(x: min(width, max(0, time * scale)) - 2.5)
                }
                .frame(width: width, height: geo.size.height, alignment: .leading)
                .contentShape(Rectangle())
                #if os(macOS)
                .onContinuousHover { phase in
                    if case .active(let point) = phase, scale > 0 {
                        hoverTime = moments.count > 1 ? point.x / scale : nil
                    } else { hoverTime = nil }
                }
                #endif
                .gesture(DragGesture(minimumDistance: 0)
                    .updating($dragging) { _, state, _ in state = true }
                    .onChanged { value in
                        guard scale > 0, abs(value.translation.width) > 3 else { return }
                        seek(min(duration, max(0, value.location.x / scale)), false)
                    }
                    .onEnded { value in
                        guard scale > 0 else { return }
                        let target = min(duration, max(0, value.location.x / scale))
                        let tap = moments.count > 1 && abs(value.translation.width) <= 3
                        if abs(value.translation.width) <= 3,
                           let hit = matches.min(by: { abs($0 - target) < abs($1 - target) }),
                           abs(hit - target) * scale <= 9 {
                            seek(hit, true)
                        } else {
                            seek(tap ? chapter(at: target)?.seconds ?? target : target, true)
                        }
                    })
                .accessibilityRepresentation {
                    ForEach(matches.sorted(), id: \.self) { hit in
                        Button("Search match at \(clock(hit))") { seek(hit, true) }
                    }
                    ForEach(moments, id: \.seconds) { moment in
                        Button("\(moment.timestamp) \(moment.title)") { seek(moment.seconds, true) }
                    }
                }
            }
            .frame(height: 26)
        }
        .padding(.top, 6)
    }
}

#if os(iOS)
import AVKit

private struct VideoSurface: UIViewRepresentable {
    final class Surface: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
    }

    let player: AVPlayer
    func makeUIView(context: Context) -> Surface { Surface() }
    func updateUIView(_ view: Surface, context: Context) {
        (view.layer as? AVPlayerLayer)?.player = player
    }
}

struct ChapterPlayer: View {
    let player: AVPlayer
    let moments: [VideoMoment]
    let matches: Set<Double>
    let initialDuration: Double
    @Binding var timelineFrame: CGRect
    @State private var visible = true
    @State private var playing = true
    @State private var muted = false
    @State private var time = 0.0
    @State private var duration = 0.0
    @State private var resume: Bool?
    @State private var expanded = false
    @State private var observer: Any?
    @State private var hideTask: Task<Void, Never>?

    var body: some View {
        VideoSurface(player: player)
            .contentShape(Rectangle())
            .onTapGesture {
                visible.toggle()
                scheduleHide()
            }
            .overlay(alignment: .bottom) {
                if visible {
                    VideoPlaybackBar(
                        player: player, scrubbing: resume != nil,
                        moments: moments, matches: matches, duration: duration, time: time,
                        playing: playing, muted: muted,
                        togglePlayback: {
                            if playing { player.pause() } else { player.play() }
                            playing.toggle()
                            scheduleHide()
                        },
                        toggleMute: {
                            player.isMuted.toggle()
                            muted = player.isMuted
                            scheduleHide()
                        },
                        expand: { expanded = true }, seek: seek
                    )
                    .padding(10)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { timelineFrame = $0 }
                    .onDisappear { timelineFrame = .zero }
                }
            }
            .fullScreenCover(isPresented: $expanded) {
                VideoPlayer(player: player).ignoresSafeArea()
                    .overlay(alignment: .topLeading) {
                        Button { expanded = false } label: {
                            Text("Done").font(.subheadline.weight(.medium)).padding(.horizontal, 16).frame(height: 44)
                        }
                        .videoMetadataAction()
                        .padding()
                    }
            }
            .onAppear {
                duration = initialDuration
                muted = player.isMuted
                let initial = player.currentTime().seconds
                time = initial.isFinite ? initial : 0
                let observed = player
                let position = $time, length = $duration, playback = $playing, scrubbing = $resume
                observer = observed.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.1, preferredTimescale: 600),
                                                             queue: .main) { [weak observed] tick in
                    MainActor.assumeIsolated {
                        guard let observed, scrubbing.wrappedValue == nil, tick.seconds.isFinite else { return }
                        if let seconds = observed.currentItem?.duration.seconds, seconds.isFinite {
                            length.wrappedValue = seconds
                        }
                        position.wrappedValue = tick.seconds
                        playback.wrappedValue = observed.rate > 0
                    }
                }
                scheduleHide()
            }
            .onDisappear {
                hideTask?.cancel()
                if let observer { player.removeTimeObserver(observer) }
                observer = nil
            }
    }

    private func seek(_ target: Double, finished: Bool) {
        hideTask?.cancel()
        if resume == nil {
            resume = player.rate > 0
            player.pause()
        }
        time = target
        let tolerance = CMTime(seconds: finished ? 0 : 0.1, preferredTimescale: 600)
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600),
                    toleranceBefore: tolerance, toleranceAfter: tolerance)
        if finished {
            if resume == true { player.play() }
            resume = nil
            scheduleHide()
        }
    }

    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, playing, !UIAccessibility.isVoiceOverRunning else { return }
            visible = false
        }
    }
}
#endif

struct VideoAnalysisSettings: View {
    @AppStorage("videoMode") private var mode = VideoMode.balanced
    @AppStorage("videoEstimate") private var estimate = 2
    @AppStorage("videoLimit") private var limit = 32
    @AppStorage("videoMonthly") private var monthly = 200

    var body: some View {
        Section {
            Picker("Analysis mode", selection: $mode) {
                ForEach(VideoMode.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
            }
            .pickerStyle(.menu)
            if mode != .local {
                Stepper("Per video · \(limit)¢", value: $limit, in: 0...500)
                Stepper("Per month · \(monthly)¢", value: $monthly, in: 0...10000, step: 10)
                Stepper("Estimate per request · \(estimate)¢", value: $estimate, in: 1...100)
            }
        } header: {
            Text("Video analysis")
        } footer: {
            Text(explanation)
        }
    }

    private var explanation: String {
        if mode == .local { return "Find scenes and read visible text on this device. Use Apple Intelligence when available." }
        let count = min(mode.requestLimit, min(limit, monthly) / max(1, estimate))
        let scope = mode == .detailed ? "Imports run locally. Choose Redo Analysis to confirm cloud analysis." : "Label key scenes automatically."
        return "\(scope) Up to \(count) cloud requests per video on this device, including retries. Limits use your estimate in US cents. Actual charges may differ."
    }
}

struct DetailedVideoRequest {
    let ids: Set<String>
    let videoIDs: Set<String>

    init?(_ items: [MediaItem]) {
        guard UserDefaults.standard.string(forKey: "videoMode") == VideoMode.detailed.rawValue else { return nil }
        videoIDs = Set(items.filter(\.isVideo).map(\.id))
        guard !videoIDs.isEmpty else { return nil }
        ids = Set(items.map(\.id))
    }

    var message: String {
        let allowance = VideoAllowance.current
        let count = min(allowance.maximum(.detailed) * videoIDs.count, allowance.monthly / allowance.estimate)
        let selection = videoIDs.count == 1 ? "this video" : "these \(videoIDs.count) videos"
        return "Up to \(count) cloud requests for \(selection), including retries. Estimated at \(count * allowance.estimate)¢ USD before cached results and remaining limits. Actual charges may differ."
    }
}

extension View {
    func detailedVideoAlert(_ pending: Binding<DetailedVideoRequest?>, redo: @escaping (Set<String>) -> Void) -> some View {
        alert("Run detailed analysis?", isPresented: Binding(
            get: { pending.wrappedValue != nil },
            set: { if !$0 { pending.wrappedValue = nil } }
        ), presenting: pending.wrappedValue) { request in
            Button("Redo Analysis") {
                VideoMode.$approvedIDs.withValue(request.videoIDs) { redo(request.ids) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { request in
            Text(request.message)
        }
    }
}

struct VideoChapterList: View {
    static let playerAnchor = "video-player-top"
    let chapters: [VideoMoment]
    let player: AVPlayer
    let scroll: ScrollViewProxy
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var active = 0

    var body: some View {
        ScrollViewReader { strip in
            ScrollView(.horizontal) {
                previews
            }
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(.viewAligned)
            .onChange(of: active, initial: true) { _, index in
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                    strip.scrollTo(index, anchor: .center)
                }
            }
            .task(id: ObjectIdentifier(player)) {
                while !Task.isCancelled {
                    let time = player.currentTime().seconds
                    let index = chapters.lastIndex { $0.seconds <= time } ?? 0
                    if active != index { active = index }
                    try? await Task.sleep(for: .milliseconds(400))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var previews: some View {
        LazyHStack(alignment: .top, spacing: 12) {
            ForEach(chapters.indices, id: \.self) { i in
                let chapter = chapters[i]
                let end = i + 1 < chapters.count ? chapters[i + 1].seconds : player.currentItem?.duration.seconds
                Button { play(chapter) } label: {
                    VStack(alignment: .leading, spacing: 7) {
                        ChapterPreview(player: player, chapter: chapter, end: end, selected: active == i)
                        Text(chapter.title)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(active == i ? .primary : .secondary)
                            .lineLimit(2, reservesSpace: true)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 2)
                    }
                    .frame(width: 150, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverEffectIfAvailable()
                .accessibilityLabel(chapter.title)
                .accessibilityHint("Plays from this chapter")
                .accessibilityAddTraits(active == i ? .isSelected : [])
                .id(i)
            }
        }
        .scrollTargetLayout()
        .padding(.vertical, 3)
    }

    private func play(_ chapter: VideoMoment) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.24)) {
            scroll.scrollTo(Self.playerAnchor, anchor: .top)
        }
        player.playMoment(chapter)
    }
}

private struct ChapterPreview: View {
    let player: AVPlayer
    let chapter: VideoMoment
    let end: Double?
    let selected: Bool
    @State private var frame: CGImage?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        ZStack {
            Rectangle().fill(.quaternary)
            if let frame {
                Image(decorative: frame, scale: 1)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "film").foregroundStyle(.secondary)
            }
        }
        .frame(width: 150, height: 94)
        .clipShape(shape)
        .overlay {
            if selected { shape.strokeBorder(.primary, lineWidth: 2) }
        }
        .task(id: chapter.seconds) {
            frame = nil
            guard let asset = player.currentItem?.asset else { return }
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 480, height: 480)
            // Prefer a settled frame just inside the chapter, never across its boundary.
            let span = max(0, (end ?? chapter.seconds) - chapter.seconds)
            let offset = span.isFinite ? min(0.45, span / 3) : 0
            generator.requestedTimeToleranceBefore = CMTime(seconds: offset, preferredTimescale: 600)
            generator.requestedTimeToleranceAfter = CMTime(seconds: offset, preferredTimescale: 600)
            let time = CMTime(seconds: chapter.seconds + offset, preferredTimescale: 600)
            let image = try? await generator.image(at: time).image
            if !Task.isCancelled { frame = image }
        }
    }
}
