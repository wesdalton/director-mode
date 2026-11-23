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

    @concurrent
    private static func decode(_ data: Data) async -> UIImage? {
        guard let image = UIImage(data: data) else { return nil }
        return await image.byPreparingForDisplay() ?? image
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
