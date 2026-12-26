import SwiftUI
import UIKit

/// Small in-memory thumbnail cache for Markdown images. The full-size file is loaded only
/// when the user taps the preview (FileViewer), so inline images stay cheap.
@MainActor
final class MarkdownImageCache {
    static let shared = MarkdownImageCache()
    private let cache = NSCache<NSString, UIImage>()

    private init() { cache.countLimit = 40 }

    func image(for key: String) -> UIImage? { cache.object(forKey: key as NSString) }
    func store(_ image: UIImage, for key: String) { cache.setObject(image, forKey: key as NSString) }
}

/// `![alt](<local path>)` rendered as a tappable preview card in assistant Markdown.
/// Uses the same authenticated `/files/raw` API as FileViewer; tapping opens the full
/// FileViewer (image zoom / share / copy path) via the Markdown file-open environment action.
struct MarkdownInlineImage: View {
    let image: MarkdownImageRef
    @EnvironmentObject private var app: AppState
    @Environment(\.openMarkdownFile) private var openFile
    @Environment(\.openURL) private var openSystemURL

    private enum Phase: Equatable {
        case loading
        case loaded
        case tooLarge
        case failed(String)
    }

    @State private var phase: Phase = .loading
    @State private var loaded: UIImage?

    private var localLink: MarkdownLocalLink? { MarkdownFileLinkParser.parseDestination(image.destination) }
    private var externalURL: URL? {
        guard let u = URL(string: image.destination), let s = u.scheme?.lowercased(), s == "http" || s == "https" else { return nil }
        return u
    }

    /// Explicit link around the image wins for tap navigation; otherwise the image itself.
    private var tapLink: MarkdownLocalLink? {
        if let raw = image.linkDestination, let l = MarkdownFileLinkParser.parseDestination(raw) { return l }
        return localLink
    }
    private var tapExternalURL: URL? {
        if let raw = image.linkDestination, let u = URL(string: raw), let s = u.scheme?.lowercased(), s == "http" || s == "https" { return u }
        return externalURL
    }

    private var title: String {
        if !image.alt.isEmpty { return image.alt }
        if let l = localLink { return PathUtil.baseName(l.path) }
        return L10n.t("图片")
    }

    private var identifierSuffix: String {
        let name = localLink.map { PathUtil.baseName($0.path) } ?? PathUtil.baseName(image.destination)
        return name.isEmpty ? "image" : name
    }

    var body: some View {
        Group {
            if externalURL != nil, localLink == nil {
                externalImage
            } else {
                localImage
            }
        }
    }

    // MARK: - Local generated file

    private var localImage: some View {
        Button {
            if let link = tapLink {
                openFile.open(link)
            } else if let url = tapExternalURL {
                openSystemURL(url)
            }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                ZStack {
                    switch phase {
                    case .loading:
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Palette.surface2)
                            .frame(height: 172)
                        VStack(spacing: 8) {
                            ProgressView().controlSize(.small).tint(Palette.accentInk)
                            Text(L10n.t("正在加载图片…"))
                                .font(Font.dshScaled(size: 12))
                                .foregroundStyle(Palette.muted)
                        }
                    case .loaded:
                        if let img = loaded ?? (localLink.flatMap { cacheImage(for: $0) }) {
                            Image(uiImage: img)
                                .resizable()
                                .scaledToFit()
                                .frame(maxWidth: .infinity)
                                .frame(maxHeight: 420)
                                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .accessibilityIdentifier("markdown.image.content")
                        }
                    case .tooLarge:
                        imagePlaceholder(icon: "photo.badge.exclamationmark", text: L10n.t("图片较大 · 点按查看原图"), height: 150)
                    case .failed(let message):
                        imagePlaceholder(icon: "photo.badge.exclamationmark", text: message.isEmpty ? L10n.t("图片加载失败 · 点按查看") : message, height: 150)
                    }
                }
                .frame(maxWidth: .infinity)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.surface2))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(Palette.line, lineWidth: 0.7)
                )
                .clipped()

                HStack(spacing: 6) {
                    Image(systemName: "photo")
                        .font(Font.dshScaled(size: 11.5, weight: .semibold))
                        .foregroundStyle(Palette.accentInk)
                    Text(title)
                        .font(Font.dshScaled(size: 12.5, weight: .medium))
                        .foregroundStyle(Palette.text)
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    Text(L10n.t("查看大图"))
                        .font(Font.dshScaled(size: 11.5, weight: .semibold))
                        .foregroundStyle(Palette.accentInk)
                    Image(systemName: "chevron.right")
                        .font(Font.dshScaled(size: 9, weight: .bold))
                        .foregroundStyle(Palette.accentInk)
                }
                .padding(.horizontal, 2)
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("markdown.image.\(identifierSuffix)")
        .accessibilityLabel(L10n.f("查看图片 · %@", title))
        .task(id: "\(app.sessionId ?? "")|\(image.destination)") { await load() }
    }

    private func imagePlaceholder(icon: String, text: String, height: CGFloat) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(Palette.muted)
            Text(text)
                .font(Font.dshScaled(size: 12))
                .foregroundStyle(Palette.muted)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .padding(.horizontal, 18)
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
    }

    private func cacheImage(for link: MarkdownLocalLink) -> UIImage? {
        guard let sid = app.sessionId else { return nil }
        return MarkdownImageCache.shared.image(for: "\(sid)|\(link.path)")
    }

    private func load() async {
        if externalURL != nil, localLink == nil { return }
        guard let link = localLink else {
            phase = .failed(L10n.t("无法识别图片路径"))
            return
        }
        guard let sid = app.sessionId else {
            phase = .failed(L10n.t("会话已关闭"))
            return
        }
        let key = "\(sid)|\(link.path)"
        if let cached = MarkdownImageCache.shared.image(for: key) {
            loaded = cached
            phase = .loaded
            return
        }
        phase = .loading
        do {
            // Avoid buffering an enormous file just for a thumbnail. Tapping still opens the
            // FileViewer, which explains the preview limit and offers sharing.
            if let stat = try? await app.api.fileStat(sessionId: sid, path: link.path),
               stat.size > PreviewLimits.imageBytes {
                phase = .tooLarge
                return
            }
            let data = try await app.api.fileRawDownload(sessionId: sid, path: link.path, maxBytes: PreviewLimits.imageBytes) { _ in }
            if Task.isCancelled { return }
            guard let decoded = ImageDownsampler.decode(data: data, maxPixel: 1600) else {
                phase = .failed(L10n.t("图片无法解码 · 点按查看"))
                return
            }
            MarkdownImageCache.shared.store(decoded, for: key)
            loaded = decoded
            phase = .loaded
        } catch let error as APIError {
            if Task.isCancelled { return }
            if app.handleUnauthorizedIfNeeded(error) { return }
            phase = .failed(app.errorText(error, action: L10n.t("加载图片")))
        } catch {
            if Task.isCancelled { return }
            phase = .failed(L10n.t("图片加载失败 · 点按查看"))
        }
    }

    // MARK: - Remote HTTP(S) image

    private var externalImage: some View {
        Button {
            if let url = tapExternalURL ?? externalURL { openSystemURL(url) }
        } label: {
            AsyncImage(url: externalURL) { state in
                switch state {
                case .success(let img):
                    img.resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                case .failure:
                    imagePlaceholder(icon: "photo.badge.exclamationmark", text: L10n.t("图片加载失败 · 点按打开"), height: 150)
                default:
                    ZStack {
                        RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.surface2).frame(height: 172)
                        ProgressView().controlSize(.small).tint(Palette.accentInk)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Palette.line, lineWidth: 0.7))
            .accessibilityIdentifier("markdown.image.\(identifierSuffix)")
            .accessibilityLabel(L10n.f("查看图片 · %@", title))
        }
        .buttonStyle(.plain)
    }
}
