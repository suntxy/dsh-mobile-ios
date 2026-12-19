import SwiftUI
import AVFoundation
import AVKit

// MARK: - Media detection

enum MediaKind: Equatable {
    case video
    case audio
}

enum MediaUtil {
    /// Containers AVPlayer can stream natively on iOS (progressive / Range).
    static let videoExtensions: Set<String> = ["mp4", "m4v", "mov", "qt", "3gp", "3g2", "m2ts"]
    static let audioExtensions: Set<String> = ["mp3", "m4a", "m4b", "aac", "wav", "wave", "aif", "aiff", "caf", "mp2", "au"]
    /// Media containers commonly found in workspaces that AVFoundation cannot decode.
    static let unsupportedExtensions: Set<String> = ["webm", "mkv", "avi", "flv", "wmv", "ogg", "oga", "opus", "flac", "ape", "wma", "rm", "rmvb", "vob"]

    static func kind(for path: String, mime: String? = nil) -> MediaKind? {
        let ext = PathUtil.fileExtension(path)
        if unsupportedExtensions.contains(ext) { return nil }
        if videoExtensions.contains(ext) { return .video }
        if audioExtensions.contains(ext) { return .audio }
        let m = (mime ?? "").lowercased()
        if m.hasPrefix("video/") { return .video }
        if m.hasPrefix("audio/") { return .audio }
        return nil
    }

    static func isUnsupportedMedia(path: String, mime: String? = nil) -> Bool {
        let ext = PathUtil.fileExtension(path)
        if unsupportedExtensions.contains(ext) { return true }
        guard kind(for: path, mime: mime) == nil else { return false }
        let m = (mime ?? "").lowercased()
        return m.hasPrefix("video/") || m.hasPrefix("audio/")
    }

    static func isMedia(path: String, mime: String? = nil) -> Bool {
        kind(for: path, mime: mime) != nil || isUnsupportedMedia(path: path, mime: mime)
    }
}

extension Fmt {
    /// mm:ss (or h:mm:ss) for media playback timelines.
    static func playbackTime(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00" }
        let total = Int(seconds.rounded(.down))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%02d:%02d", m, s)
    }
}

// MARK: - Playback model

/// Owns an `AVPlayer` fed by the gateway's `/files/raw` URL (device token in the query string).
/// AVFoundation issues its own HTTP Range requests, so seeking and playback are streamed on demand.
@MainActor
final class MediaPlaybackModel: ObservableObject {
    let url: URL
    let kind: MediaKind
    let player: AVPlayer

    @Published private(set) var isPlaying = false
    @Published private(set) var isBuffering = false
    @Published private(set) var ready = false
    @Published private(set) var currentTime: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var errorText: String?
    @Published private(set) var ended = false

    private var item: AVPlayerItem
    private var timeObserver: Any?
    private var itemStatusObs: NSKeyValueObservation?
    private var itemDurationObs: NSKeyValueObservation?
    private var timeControlObs: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var stopped = false
    /// Incremented on every seek/cancel so a late `seek` completion cannot override newer user intent.
    private var seekGeneration: UInt64 = 0
    /// What the user last asked for (play vs pause), independent of transient buffering states.
    private var wantsPlayback = false

    init(url: URL, kind: MediaKind) {
        self.url = url
        self.kind = kind
        let asset = AVURLAsset(url: url)
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 4
        self.item = item
        self.player = AVPlayer(playerItem: item)
        self.player.automaticallyWaitsToMinimizeStalling = true
        observeItem(item)
        observePlayer()
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            Task { @MainActor in self?.tick(time) }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.handleEnded() }
        }
    }

    private func observeItem(_ item: AVPlayerItem) {
        itemStatusObs = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            let status = item.status
            let err = item.error
            let dur = item.duration
            Task { @MainActor in
                self?.itemStatusChanged(status, error: err, duration: dur)
            }
        }
        itemDurationObs = item.observe(\.duration, options: [.new]) { [weak self] item, _ in
            let secs = CMTimeGetSeconds(item.duration)
            Task { @MainActor in
                if secs.isFinite, secs > 0, let self { self.duration = secs }
            }
        }
    }

    private func observePlayer() {
        timeControlObs = player.observe(\.timeControlStatus, options: [.new]) { [weak self] p, _ in
            let status = p.timeControlStatus
            Task { @MainActor in
                guard let self else { return }
                switch status {
                case .playing:
                    self.isPlaying = true
                    self.isBuffering = false
                    self.ended = false
                case .waitingToPlayAtSpecifiedRate:
                    self.isBuffering = true
                    self.isPlaying = false
                case .paused:
                    self.isPlaying = false
                    self.isBuffering = false
                @unknown default:
                    break
                }
            }
        }
    }

    private func itemStatusChanged(_ status: AVPlayerItem.Status, error: Error?, duration dur: CMTime) {
        switch status {
        case .readyToPlay:
            ready = true
            errorText = nil
            let secs = CMTimeGetSeconds(dur)
            if secs.isFinite, secs > 0 { duration = secs }
        case .failed:
            ready = false
            isBuffering = false
            isPlaying = false
            errorText = Self.describe(error)
        case .unknown:
            break
        @unknown default:
            break
        }
    }

    static func describe(_ error: Error?) -> String {
        guard let error else { return L10n.t("无法播放该媒体（格式不受支持或网络中断）") }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain, let urlErr = error as? URLError {
            return APIClient.describe(urlErr)
        }
        if ns.domain == AVFoundationErrorDomain {
            return L10n.f("媒体无法播放（错误 %@）· 格式不受支持或数据损坏，可分享到其他 App 播放", "\(ns.code)")
        }
        return L10n.f("无法播放该媒体 · %@", "\(ns.localizedDescription)")
    }

    private func tick(_ time: CMTime) {
        guard !ended else { return }
        let secs = CMTimeGetSeconds(time)
        if secs.isFinite, secs >= 0 { currentTime = secs }
        if duration <= 0, let d = player.currentItem?.duration {
            let ds = CMTimeGetSeconds(d)
            if ds.isFinite, ds > 0 { duration = ds }
        }
    }

    private func handleEnded() {
        isPlaying = false
        isBuffering = false
        wantsPlayback = false
        ended = true
        currentTime = duration
    }

    // MARK: controls

    func activateAudio() {
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .moviePlayback, options: [])
        try? s.setActive(true)
    }

    func play() {
        guard errorText == nil, !stopped else { return }
        activateAudio()
        wantsPlayback = true
        if ended || (duration > 0 && currentTime >= duration - 0.05) {
            ended = false
            currentTime = 0
            player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
        }
        player.play()
    }

    func pause() {
        wantsPlayback = false
        player.pause()
    }

    func togglePlay() {
        if isPlaying || isBuffering {
            pause()
        } else {
            play()
        }
    }

    func seek(toFraction fraction: Double) {
        guard duration > 0, ready else { return }
        let clamped = min(max(fraction, 0), 1)
        let targetSeconds = clamped * duration
        let target = CMTime(seconds: targetSeconds, preferredTimescale: 600)
        // Only resume after the seek if playback was active when the scrub started AND the user has
        // not paused or issued another seek since.
        let resume = isPlaying || isBuffering || wantsPlayback
        wantsPlayback = resume
        seekGeneration &+= 1
        let generation = seekGeneration
        ended = false
        currentTime = targetSeconds
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.stopped, self.seekGeneration == generation else { return }
                if self.wantsPlayback { self.player.play() }
            }
        }
    }

    /// Stops playback and releases AVFoundation resources (called when leaving the viewer).
    func stop() {
        guard !stopped else { return }
        stopped = true
        wantsPlayback = false
        seekGeneration &+= 1
        player.pause()
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        itemStatusObs?.invalidate()
        itemDurationObs?.invalidate()
        timeControlObs?.invalidate()
        itemStatusObs = nil
        itemDurationObs = nil
        timeControlObs = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        player.replaceCurrentItem(with: nil)
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }

    /// Safety net: if the view is torn down without `onDisappear` (e.g. identity change on retry),
    /// release the time observer, KVO observations, notification token and audio session.
    deinit {
        guard !stopped else { return }
        player.pause()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        itemStatusObs?.invalidate()
        itemDurationObs?.invalidate()
        timeControlObs?.invalidate()
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        player.replaceCurrentItem(with: nil)
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }
}

// MARK: - AVKit surfaces

struct AVPlayerSurface: UIViewControllerRepresentable {
    let player: AVPlayer
    var showsControls: Bool

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        vc.player = player
        vc.showsPlaybackControls = showsControls
        vc.videoGravity = .resizeAspect
        vc.view.backgroundColor = .black
        vc.updatesNowPlayingInfoCenter = false
        return vc
    }

    func updateUIViewController(_ vc: AVPlayerViewController, context: Context) {
        if vc.player !== player { vc.player = player }
        if vc.showsPlaybackControls != showsControls { vc.showsPlaybackControls = showsControls }
    }
}

// MARK: - Player view

struct MediaPlayerView: View {
    let url: URL
    let kind: MediaKind
    let fileName: String
    let size: Int?
    let mime: String

    @State private var attempt = 0

    var body: some View {
        MediaPlayerBody(url: url, kind: kind, fileName: fileName, size: size, mime: mime, onRetry: { attempt += 1 })
            .id(attempt)
    }
}

private struct MediaPlayerBody: View {
    let url: URL
    let kind: MediaKind
    let fileName: String
    let size: Int?
    let mime: String
    let onRetry: () -> Void

    @StateObject private var model: MediaPlaybackModel
    @State private var scrubFraction: Double = 0
    @State private var scrubbing = false
    @State private var showFullscreen = false

    init(url: URL, kind: MediaKind, fileName: String, size: Int?, mime: String, onRetry: @escaping () -> Void) {
        self.url = url
        self.kind = kind
        self.fileName = fileName
        self.size = size
        self.mime = mime
        self.onRetry = onRetry
        _model = StateObject(wrappedValue: MediaPlaybackModel(url: url, kind: kind))
    }

    var body: some View {
        ZStack {
            Palette.bg.ignoresSafeArea()
            if let err = model.errorText {
                errorView(err)
            } else if kind == .video {
                videoLayout
            } else {
                audioLayout
            }
        }
        .onDisappear { model.stop() }
        .fullScreenCover(isPresented: $showFullscreen) {
            ZStack {
                Color.black.ignoresSafeArea()
                AVPlayerSurface(player: model.player, showsControls: true)
                    .ignoresSafeArea()
                VStack {
                    HStack {
                        Button {
                            showFullscreen = false
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "chevron.down").font(Font.dshScaled(size: 13, weight: .semibold))
                                Text(L10n.t("退出全屏")).font(Font.dshScaled(size: 13, weight: .semibold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Capsule().fill(Color.black.opacity(0.55)))
                            .overlay(Capsule().stroke(Color.white.opacity(0.2), lineWidth: 0.8))
                        }
                        .buttonStyle(PressableStyle())
                        .accessibilityIdentifier("media.fullscreenClose")
                        Spacer()
                    }
                    .padding(16)
                    Spacer()
                }
            }
        }
    }

    // MARK: video

    private var videoLayout: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.black
                AVPlayerSurface(player: model.player, showsControls: false)
                    .accessibilityIdentifier("media.videoPlayer")
                if !model.ready {
                    VStack(spacing: 8) {
                        ProgressView().controlSize(.small).tint(Palette.accentInk)
                        Text(L10n.t("正在加载媒体…")).font(Font.dshScaled(size: 12.5)).foregroundStyle(Palette.muted)
                    }
                    .accessibilityIdentifier("media.loading")
                }
                if model.ready && !model.isPlaying && !model.isBuffering {
                    Button {
                        model.play()
                    } label: {
                        ZStack {
                            Circle().fill(Color.black.opacity(0.55)).frame(width: 64, height: 64)
                            Circle().stroke(Color.white.opacity(0.35), lineWidth: 1).frame(width: 64, height: 64)
                            Image(systemName: model.ended ? "arrow.counterclockwise" : "play.fill")
                                .font(Font.dshScaled(size: 24, weight: .semibold))
                                .foregroundStyle(.white)
                                .offset(x: model.ended ? 0 : 2)
                        }
                    }
                    .buttonStyle(PressableStyle())
                    .accessibilityLabel(model.ended ? L10n.t("重新播放") : L10n.t("播放"))
                    .accessibilityIdentifier("media.playPause")
                }
                if model.isBuffering {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini).tint(.white)
                        Text(L10n.t("缓冲中…")).font(Font.dshScaled(size: 11.5, weight: .medium)).foregroundStyle(.white)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color.black.opacity(0.6)))
                    .accessibilityIdentifier("media.buffering")
                }
            }
            .frame(maxWidth: .infinity)
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .background(Color.black)

            transportBar
            streamingHint
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    // MARK: audio

    private var audioLayout: some View {
        ScrollView {
            VStack(spacing: 18) {
                Spacer(minLength: 18)
                ZStack {
                    Circle()
                        .fill(LinearGradient(colors: [Palette.accent.opacity(0.32), Palette.purple.opacity(0.22)], startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 176, height: 176)
                    Circle().stroke(Palette.line2, lineWidth: 1).frame(width: 176, height: 176)
                    Image(systemName: "music.note")
                        .font(Font.dshScaled(size: 62, weight: .medium))
                        .foregroundStyle(Palette.accentInk)
                        .scaleEffect(model.isPlaying ? 1.04 : 1.0)
                        .animation(AppMotion.enabled ? .easeInOut(duration: 0.35) : nil, value: model.isPlaying)
                }
                .accessibilityIdentifier("media.audioArtwork")
                VStack(spacing: 4) {
                    Text(fileName)
                        .font(Font.dshScaled(size: 16, weight: .semibold))
                        .foregroundStyle(Palette.text)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                    Text(mime.isEmpty ? "Audio" : mime)
                        .font(Typo.mono(11))
                        .foregroundStyle(Palette.faint)
                }
                if !model.ready {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small).tint(Palette.accentInk)
                        Text(L10n.t("正在加载媒体…")).font(Font.dshScaled(size: 12.5)).foregroundStyle(Palette.muted)
                    }
                    .accessibilityIdentifier("media.loading")
                } else {
                    Button {
                        model.togglePlay()
                    } label: {
                        ZStack {
                            Circle().fill(Palette.accent).frame(width: 68, height: 68)
                            if model.isBuffering {
                                ProgressView().controlSize(.small).tint(.white)
                            } else {
                                Image(systemName: model.isPlaying ? "pause.fill" : (model.ended ? "arrow.counterclockwise" : "play.fill"))
                                    .font(Font.dshScaled(size: 26, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .offset(x: model.isPlaying || model.ended ? 0 : 2)
                            }
                        }
                    }
                    .buttonStyle(PressableStyle())
                    .accessibilityLabel(model.isPlaying ? L10n.t("暂停") : L10n.t("播放"))
                    .accessibilityIdentifier("media.playPause")
                    .padding(.top, 2)
                }
                VStack(spacing: 8) {
                    scrubber
                    HStack {
                        Text(timeText)
                            .font(Typo.mono(11.5))
                            .foregroundStyle(Palette.muted)
                            .accessibilityIdentifier("media.time")
                        Spacer()
                        Pill(text: L10n.t("流式播放"), tone: .accent, icon: "dot.radiowaves.left.and.right")
                    }
                }
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.surface))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Palette.line, lineWidth: 1))
                streamingHint
                Spacer(minLength: 20)
            }
            .padding(.horizontal, 22)
            .padding(.top, 8)
        }
        .accessibilityIdentifier("media.audio")
    }

    // MARK: shared controls

    private var transportBar: some View {
        VStack(spacing: 8) {
            scrubber
            HStack(spacing: 12) {
                Button {
                    model.togglePlay()
                } label: {
                    Image(systemName: model.isPlaying ? "pause.fill" : (model.ended ? "arrow.counterclockwise" : "play.fill"))
                        .font(Font.dshScaled(size: 15, weight: .semibold))
                        .foregroundStyle(Palette.text)
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(Palette.surface2))
                        .overlay(Circle().stroke(Palette.line, lineWidth: 0.8))
                }
                .buttonStyle(PressableStyle())
                .disabled(!model.ready)
                .opacity(model.ready ? 1 : 0.4)
                .accessibilityLabel(model.isPlaying ? L10n.t("暂停") : L10n.t("播放"))
                .accessibilityIdentifier("media.transportToggle")

                Text(timeText)
                    .font(Typo.mono(11.5))
                    .foregroundStyle(Palette.muted)
                    .accessibilityIdentifier("media.time")

                Spacer(minLength: 4)

                Button {
                    showFullscreen = true
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(Font.dshScaled(size: 13, weight: .semibold))
                        .foregroundStyle(Palette.muted)
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(Palette.surface2))
                        .overlay(Circle().stroke(Palette.line, lineWidth: 0.8))
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel(L10n.t("全屏播放"))
                .accessibilityIdentifier("media.fullscreen")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Palette.surface)
    }

    private var scrubber: some View {
        Slider(
            value: Binding(
                get: {
                    if scrubbing { return scrubFraction }
                    guard model.duration > 0 else { return 0 }
                    return min(max(model.currentTime / model.duration, 0), 1)
                },
                set: { newValue in
                    scrubFraction = newValue
                }
            ),
            in: 0...1,
            onEditingChanged: { editing in
                if editing {
                    scrubFraction = model.duration > 0 ? min(max(model.currentTime / model.duration, 0), 1) : 0
                    scrubbing = true
                } else {
                    model.seek(toFraction: scrubFraction)
                    scrubbing = false
                }
            }
        )
        .tint(Palette.accent)
        .disabled(!model.ready || model.duration <= 0)
        .accessibilityLabel(L10n.t("播放进度"))
        .accessibilityIdentifier("media.scrubber")
    }

    private var timeText: String {
        let total = model.duration > 0 ? Fmt.playbackTime(model.duration) : "--:--"
        return "\(Fmt.playbackTime(model.currentTime)) / \(total)"
    }

    private var streamingHint: some View {
        HStack(spacing: 5) {
            Image(systemName: "dot.radiowaves.left.and.right").font(Font.dshScaled(size: 10, weight: .semibold))
            Text(L10n.t("边下边播 · 按需请求 Range，拖动进度条即时跳转"))
                .font(Font.dshScaled(size: 10.5))
                .multilineTextAlignment(.center)
        }
        .foregroundStyle(Palette.faint)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private func errorView(_ message: String) -> some View {
        VStack(spacing: 14) {
            EmptyHint(icon: "exclamationmark.triangle", title: L10n.t("无法播放该媒体"), detail: message)
                .accessibilityIdentifier("media.error")
            PrimaryButton(title: L10n.t("重试"), icon: "arrow.clockwise", tone: .neutral) {
                onRetry()
            }
            .padding(.horizontal, 36)
            Text(L10n.t("也可以使用右上角分享，在系统播放器中打开或保存到本地"))
                .font(Font.dshScaled(size: 11.5))
                .foregroundStyle(Palette.faint)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .padding(.bottom, 24)
    }
}
