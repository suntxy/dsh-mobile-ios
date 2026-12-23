import Foundation
import UIKit
import UniformTypeIdentifiers

/// A picker result waiting in the composer (not yet sent to the gateway).
struct PendingAttachment: Identifiable, Equatable {
    let id = UUID()
    var name: String
    var mimeType: String
    var data: Data
    var isImage: Bool

    var sizeLabel: String {
        ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)
    }

    /// Keep payloads within the gateway's attachment request budget.
    static let maxBytes = 6 * 1024 * 1024

    static func fromImageData(_ data: Data, name: String) -> PendingAttachment? {
        var bytes = data
        var mime = "image/jpeg"
        // Phone photos are often 3–8 MB HEIC/JPEG; resize + JPEG-compress so one image
        // comfortably fits through the local gateway and the host attachment path.
        if let image = UIImage(data: data) {
            let maxSide: CGFloat = 1600
            let longest = max(image.size.width, image.size.height)
            var resized = image
            if longest > maxSide {
                let scale = maxSide / longest
                let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
                let format = UIGraphicsImageRendererFormat()
                format.scale = 1
                resized = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                    image.draw(in: CGRect(origin: .zero, size: size))
                }
            }
            if let jpeg = resized.jpegData(compressionQuality: 0.72) {
                bytes = jpeg
                mime = "image/jpeg"
            }
        }
        guard bytes.count <= maxBytes else { return nil }
        let base = (name as NSString).deletingPathExtension
        let safe = base.isEmpty ? "photo" : base
        return PendingAttachment(name: safe + ".jpg", mimeType: mime, data: bytes, isImage: true)
    }

    static func fromFile(url: URL) -> PendingAttachment? {
        let secured = url.startAccessingSecurityScopedResource()
        defer { if secured { url.stopAccessingSecurityScopedResource() } }
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentTypeKey]),
              let size = values.fileSize, size <= maxBytes,
              let data = try? Data(contentsOf: url) else { return nil }
        let type = values.contentType ?? UTType(filenameExtension: url.pathExtension) ?? .data
        let mime = type.preferredMIMEType ?? "application/octet-stream"
        let name = url.lastPathComponent
        return PendingAttachment(name: name, mimeType: mime, data: data, isImage: type.conforms(to: .image))
    }
}
