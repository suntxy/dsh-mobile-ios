import SwiftUI
import UIKit

/// A request to open a local image directly in the full-screen viewer. Presented at RootView
/// level via `.fullScreenCover` so no intermediate file page is pushed first.
struct PhotoPreviewRequest: Identifiable, Equatable {
    let id: UUID
    let sessionId: String
    let path: String
    let title: String?

    init(sessionId: String, path: String, title: String? = nil) {
        self.id = UUID()
        self.sessionId = sessionId
        self.path = path
        self.title = title
    }
}

enum PhotoPreviewPolicy {
    /// Matches FileContentView's image branch: bitmap images (but not SVG, which UIImage
    /// cannot decode) can go straight to the Photos-style full-screen viewer.
    static func canPreview(_ path: String) -> Bool {
        let ext = PathUtil.fileExtension(path).lowercased()
        return PathUtil.isImage(path) && ext != "svg"
    }
}

/// Full-screen, Photos-style image viewer. Presented via `.fullScreenCover` so it covers the
/// whole window (including the iPad sidebar and status bar) rather than being confined to the
/// file-viewer content pane. Supports pinch-to-zoom, double-tap zoom and pan while zoomed;
/// one tap toggles the chrome, the close button returns to the caller.
struct PhotoViewerScreen: View {
    let image: UIImage
    let fileName: String
    let path: String
    let rawData: Data?
    let onClose: () -> Void

    @State private var chromeVisible = true
    @State private var shareURL: URL?
    @State private var showShare = false
    @State private var shareError: String?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            ZoomablePhotoView(image: image) {
                withAnimation(.easeInOut(duration: 0.16)) { chromeVisible.toggle() }
            }
            .ignoresSafeArea()

            VStack(spacing: 0) {
                topBar
                Spacer(minLength: 0)
                if chromeVisible {
                    Text(L10n.t("双指缩放 · 双击放大 · 拖动平移"))
                        .font(Font.dshScaled(size: 11.5, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.68))
                        .shadow(color: .black.opacity(0.7), radius: 3, y: 1)
                        .padding(.bottom, 10)
                        .accessibilityHidden(true)
                }
            }
            .opacity(chromeVisible ? 1 : 0)
            .allowsHitTesting(chromeVisible)
            .animation(.easeInOut(duration: 0.16), value: chromeVisible)

            if let err = shareError {
                VStack {
                    Spacer()
                    Text(err)
                        .font(Font.dshScaled(size: 12, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(Color.black.opacity(0.72)))
                        .padding(.bottom, 48)
                }
                .transition(.opacity)
            }
        }
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .sheet(isPresented: $showShare) {
            if let u = shareURL { ActivityView(items: [u]) }
        }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(Font.dshScaled(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(Color.black.opacity(0.52)))
                    .overlay(Circle().stroke(Color.white.opacity(0.18), lineWidth: 0.8))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.t("关闭"))
            .accessibilityIdentifier("photo.close")

            VStack(alignment: .leading, spacing: 1) {
                Text(fileName.isEmpty ? L10n.t("图片") : fileName)
                    .font(Font.dshScaled(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if !path.isEmpty {
                    Text(path)
                        .font(Typo.mono(10.5))
                        .foregroundStyle(Color.white.opacity(0.62))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .shadow(color: .black.opacity(0.55), radius: 2, y: 1)

            Spacer(minLength: 4)

            Button {
                presentShare()
            } label: {
                Image(systemName: "square.and.arrow.up")
                    .font(Font.dshScaled(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(Color.black.opacity(0.52)))
                    .overlay(Circle().stroke(Color.white.opacity(0.18), lineWidth: 0.8))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(rawData == nil)
            .opacity(rawData == nil ? 0.45 : 1)
            .accessibilityLabel(L10n.t("分享图片"))
            .accessibilityIdentifier("photo.share")
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 14)
        .background(
            LinearGradient(colors: [Color.black.opacity(0.62), Color.black.opacity(0)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea(edges: .top)
        )
    }

    private func presentShare() {
        guard let data = rawData else { return }
        do {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dsh-photo-share", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent(fileName.isEmpty ? "image" : fileName)
            try data.write(to: url, options: .atomic)
            shareError = nil
            shareURL = url
            showShare = true
        } catch {
            shareError = L10n.t("无法准备分享文件")
        }
    }
}

/// UIKit-backed zoomable image surface. A `UIScrollView` gives us Photos-quality pinch zoom,
/// rubber-banding and panning that tracks the finger; a double tap toggles 1× ↔ 2.5×.
struct ZoomablePhotoView: UIViewRepresentable {
    let image: UIImage
    let onSingleTap: () -> Void

    func makeUIView(context: Context) -> PhotoZoomScrollView {
        let view = PhotoZoomScrollView()
        view.setImage(image)
        view.onSingleTap = onSingleTap
        return view
    }

    func updateUIView(_ uiView: PhotoZoomScrollView, context: Context) {
        uiView.onSingleTap = onSingleTap
        uiView.setImage(image)
    }
}

final class PhotoZoomScrollView: UIScrollView, UIScrollViewDelegate {
    private let imageView = UIImageView()
    var onSingleTap: (() -> Void)?
    private var lastBoundsSize: CGSize = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        delegate = self
        bouncesZoom = true
        alwaysBounceVertical = false
        alwaysBounceHorizontal = false
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        minimumZoomScale = 1
        maximumZoomScale = 5
        backgroundColor = .black
        imageView.contentMode = .scaleAspectFit
        imageView.isUserInteractionEnabled = false
        addSubview(imageView)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)

        let singleTap = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap))
        singleTap.require(toFail: doubleTap)
        addGestureRecognizer(singleTap)

        isAccessibilityElement = true
        accessibilityTraits = [.image]
        accessibilityLabel = L10n.t("图片预览")
        accessibilityHint = L10n.t("双指缩放，双击放大，拖动平移；点按显示或隐藏控制条")
        accessibilityIdentifier = "photo.image"
        updateAccessibilityZoom()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setImage(_ image: UIImage) {
        guard imageView.image !== image else { return }
        imageView.image = image
        layoutImageIfNeeded(force: true)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutImageIfNeeded(force: false)
    }

    private func layoutImageIfNeeded(force: Bool) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        guard force || bounds.size != lastBoundsSize else { return }
        lastBoundsSize = bounds.size
        zoomScale = 1
        imageView.transform = .identity
        imageView.frame = CGRect(origin: .zero, size: bounds.size)
        contentSize = bounds.size
        contentInset = .zero
        contentOffset = .zero
        updateAccessibilityZoom()
    }

    @objc private func handleSingleTap() {
        onSingleTap?()
    }

    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        if zoomScale > 1.05 {
            setZoomScale(1, animated: true)
            return
        }
        let target = min(maximumZoomScale, 2.5)
        let size = CGSize(width: bounds.width / target, height: bounds.height / target)
        let point = gesture.location(in: self)
        let x = max(0, min(point.x - size.width / 2, max(0, bounds.width - size.width)))
        let y = max(0, min(point.y - size.height / 2, max(0, bounds.height - size.height)))
        zoom(to: CGRect(origin: CGPoint(x: x, y: y), size: size), animated: true)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        updateAccessibilityZoom()
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        updateAccessibilityZoom()
    }

    private func updateAccessibilityZoom() {
        let pct = Int((zoomScale * 100).rounded())
        accessibilityValue = "\(pct)%"
    }
}

/// Loads a conversation image and shows it immediately in the Photos-style full-screen viewer.
/// This is the presentation used for inline images, Markdown image links and image file chips:
/// the full-screen cover appears directly from RootView — there is no FileViewer page, route
/// push, or second transition before the photo.
struct PhotoPreviewViewer: View {
    @EnvironmentObject var app: AppState
    let request: PhotoPreviewRequest

    private enum Phase: Equatable {
        case loading
        case loaded
        case failed(String)
        case tooLarge(Int)
    }

    @State private var phase: Phase = .loading
    @State private var image: UIImage?
    @State private var rawData: Data?
    @State private var progress: DownloadProgress?
    @State private var attempt = 0

    private var title: String {
        if let t = request.title?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
            return t
        }
        let base = PathUtil.baseName(request.path)
        return base.isEmpty ? L10n.t("图片") : base
    }

    private var taskKey: String { "\(request.id.uuidString)-\(attempt)" }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            switch phase {
            case .loading:
                loadingView
            case .loaded:
                if let image {
                    PhotoViewerScreen(image: image,
                                      fileName: title,
                                      path: request.path,
                                      rawData: rawData,
                                      onClose: { app.closePhotoPreview() })
                } else {
                    loadingView
                }
            case .failed(let message):
                failureView(message)
            case .tooLarge(let size):
                tooLargeView(size)
            }
        }
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .task(id: taskKey) { await load() }
    }

    // MARK: - states

    private var loadingView: some View {
        ZStack(alignment: .topLeading) {
            VStack(spacing: 12) {
                ProgressView()
                    .controlSize(.regular)
                    .tint(.white)
                Text(title)
                    .font(Font.dshScaled(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                Text(L10n.t("正在加载图片…"))
                    .font(Font.dshScaled(size: 12.5))
                    .foregroundStyle(Color.white.opacity(0.62))
                if let p = progress, let f = p.fraction {
                    ProgressView(value: f)
                        .progressViewStyle(.linear)
                        .tint(.white)
                        .frame(width: 180)
                    Text("\(Int((f * 100).rounded()))%")
                        .font(Typo.mono(10.5))
                        .foregroundStyle(Color.white.opacity(0.58))
                }
            }
            .padding(.horizontal, 30)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("photo.loading")

            closeButton
                .padding(.leading, 16)
                .padding(.top, 8)
        }
    }

    private func failureView(_ message: String) -> some View {
        ZStack(alignment: .topLeading) {
            VStack(spacing: 12) {
                Image(systemName: "photo.badge.exclamationmark")
                    .font(.system(size: 34, weight: .light))
                    .foregroundStyle(Color.white.opacity(0.75))
                Text(title)
                    .font(Font.dshScaled(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                Text(message)
                    .font(Font.dshScaled(size: 12.5))
                    .foregroundStyle(Color.white.opacity(0.62))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
                HStack(spacing: 10) {
                    Button {
                        attempt += 1
                    } label: {
                        Text(L10n.t("重试"))
                            .font(Font.dshScaled(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)
                            .background(Capsule().fill(Color.white.opacity(0.16)))
                            .overlay(Capsule().stroke(Color.white.opacity(0.25), lineWidth: 0.8))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("photo.retry")

                    Button {
                        app.closePhotoPreview()
                    } label: {
                        Text(L10n.t("关闭"))
                            .font(Font.dshScaled(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)
                            .background(Capsule().fill(Color.white.opacity(0.16)))
                            .overlay(Capsule().stroke(Color.white.opacity(0.25), lineWidth: 0.8))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("photo.dismiss")
                }
                .padding(.top, 4)
            }
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            closeButton
                .padding(.leading, 16)
                .padding(.top, 8)
        }
    }

    private func tooLargeView(_ size: Int) -> some View {
        ZStack(alignment: .topLeading) {
            VStack(spacing: 12) {
                Image(systemName: "photo.badge.exclamationmark")
                    .font(.system(size: 34, weight: .light))
                    .foregroundStyle(Color.white.opacity(0.75))
                Text(title)
                    .font(Font.dshScaled(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                Text(L10n.f("图片大小 %@，超过 App 内预览上限 %@", Fmt.bytes(size), PreviewLimits.sizeText(for: .image)))
                    .font(Font.dshScaled(size: 12.5))
                    .foregroundStyle(Color.white.opacity(0.62))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
                HStack(spacing: 10) {
                    Button {
                        openFileFallback()
                    } label: {
                        Text(L10n.t("查看文件"))
                            .font(Font.dshScaled(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)
                            .background(Capsule().fill(Color.white.opacity(0.16)))
                            .overlay(Capsule().stroke(Color.white.opacity(0.25), lineWidth: 0.8))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("photo.openFile")

                    Button {
                        app.closePhotoPreview()
                    } label: {
                        Text(L10n.t("关闭"))
                            .font(Font.dshScaled(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)
                            .background(Capsule().fill(Color.white.opacity(0.16)))
                            .overlay(Capsule().stroke(Color.white.opacity(0.25), lineWidth: 0.8))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("photo.dismiss")
                }
                .padding(.top, 4)
            }
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            closeButton
                .padding(.leading, 16)
                .padding(.top, 8)
        }
    }

    private var closeButton: some View {
        Button {
            app.closePhotoPreview()
        } label: {
            Image(systemName: "xmark")
                .font(Font.dshScaled(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .background(Circle().fill(Color.black.opacity(0.52)))
                .overlay(Circle().stroke(Color.white.opacity(0.18), lineWidth: 0.8))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.t("关闭"))
        .accessibilityIdentifier("photo.close")
    }

    // MARK: - loading

    private func load() async {
        phase = .loading
        image = nil
        rawData = nil
        progress = nil
        let sid = request.sessionId

        // Fast size check: never pull an oversized image into memory just to reject it.
        if let stat = try? await app.api.fileStat(sessionId: sid, path: request.path),
           stat.size > PreviewLimits.imageBytes {
            phase = .tooLarge(stat.size)
            return
        }

        do {
            let data = try await app.api.fileRawDownload(
                sessionId: sid,
                path: request.path,
                maxBytes: PreviewLimits.imageBytes
            ) { p in
                Task { @MainActor in
                    if case .loading = phase { progress = p }
                }
            }
            guard !Task.isCancelled else { return }
            guard let decoded = ImageDownsampler.decode(data: data) else {
                phase = .failed(L10n.t("图片无法解码"))
                return
            }
            rawData = data
            image = decoded
            phase = .loaded
        } catch let limit as FileLimitExceeded {
            phase = .tooLarge(limit.size)
        } catch let e as APIError {
            if app.handleUnauthorizedIfNeeded(e) {
                app.closePhotoPreview()
                return
            }
            phase = .failed(app.errorText(e, action: L10n.t("加载图片")))
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    private func openFileFallback() {
        let path = request.path
        app.closePhotoPreview()
        // Let the cover dismiss first; only the too-large state uses this path, which the
        // FileViewer renders as its limit/share page (not another full-screen transition).
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            app.openRoute(.file(path))
        }
    }
}
