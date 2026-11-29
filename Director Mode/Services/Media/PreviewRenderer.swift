import ImageIO
import SwiftUI
import UIKit

/// Displays remote preview frames without routing each frame through SwiftUI observation (§12.3).
@MainActor
final class PreviewRenderer {
    private weak var imageView: UIImageView?
    private(set) var lastFrameUptime: Double = 0
    private(set) var lastHeader: PreviewHeader?
    private var decoding = false
    private var latestPending: (PreviewHeader, Data)?
    private(set) var currentImage: UIImage?

    func attach(_ view: UIImageView) {
        imageView = view
        view.image = currentImage
    }

    /// Latest-wins decode: at most one decode in flight, older pending frames are dropped.
    func enqueue(header: PreviewHeader, jpeg: Data) {
        guard (1...2048).contains(header.width), (1...2048).contains(header.height) else { return }
        if let last = lastHeader, header.mediaEpoch == last.mediaEpoch, header.frameID <= last.frameID { return }
        latestPending = (header, jpeg)
        guard !decoding else { return }
        decodeNext()
    }

    private func decodeNext() {
        guard let (header, jpeg) = latestPending else { decoding = false; return }
        latestPending = nil
        decoding = true
        Task {
            let image = await Self.decode(jpeg)
            if let image {
                self.currentImage = image
                self.lastHeader = header
                self.lastFrameUptime = ProcessInfo.processInfo.systemUptime
                self.imageView?.image = image
            }
            self.decodeNext()
        }
    }

    /// Downsampled decode: the declared header size is not trusted, so a tiny JPEG claiming a huge
    /// canvas can't force a full-size allocation.
    @concurrent
    private static func decode(_ data: Data) async -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
              w <= 4096, h <= 4096 else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1440,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }

    var age: Double { lastFrameUptime == 0 ? .infinity : ProcessInfo.processInfo.systemUptime - lastFrameUptime }
}

struct RemotePreviewView: UIViewRepresentable {
    let renderer: PreviewRenderer

    func makeUIView(context: Context) -> UIImageView {
        let view = UIImageView()
        view.contentMode = .scaleAspectFill
        view.clipsToBounds = true
        view.backgroundColor = .black
        // The image's intrinsic size must never drive layout; the viewport frame does.
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.setContentHuggingPriority(.defaultLow, for: .vertical)
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        renderer.attach(view)
        return view
    }

    func updateUIView(_ view: UIImageView, context: Context) {}

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIImageView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 300, height: 400))
    }
}
