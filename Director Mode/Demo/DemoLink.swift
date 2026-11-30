#if DIRECTOR_DEMO
import Foundation

/// In-process link between the local session and the scripted demo partner. FIFO delivery on main.
@MainActor
final class DemoLink: SessionLink {
    var onEvent: ((SessionLinkEvent) -> Void)?
    weak var peer: DemoLink?
    nonisolated let previewSink: @Sendable (PreviewHeader, Data) -> Void
    private final class Box: @unchecked Sendable {
        // Only read and written on the main queue.
        weak var link: DemoLink?
    }
    private let box = Box()
    private var closed = false

    init() {
        let box = self.box
        previewSink = { header, data in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { box.link?.deliverToPeer(.preview(header, data)) }
            }
        }
        box.link = self
    }

    static func pair() -> (DemoLink, DemoLink) {
        let a = DemoLink(), b = DemoLink()
        a.peer = b
        b.peer = a
        return (a, b)
    }

    private func deliverToPeer(_ event: SessionLinkEvent) {
        guard !closed else { return }
        peer?.onEvent?(event)
    }

    func send(_ message: ControlMessage) {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.deliverToPeer(.control(message)) }
        }
    }

    func sendResource(assetID: AssetID, data: Data, from start: Int) async -> Bool {
        var offset = max(0, min(start, data.count))
        while offset < data.count {
            let end = min(offset + WireProtocol.chunkSize, data.count)
            let chunk = data.subdata(in: offset..<end)
            let o = UInt64(offset)
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.deliverToPeer(.chunk(assetID, o, chunk)) }
            }
            offset = end
            await Task.yield()
        }
        return true
    }

    func pause() { send(.paused) }
    func resume() { send(.resumed) }

    func close() {
        guard !closed else { return }
        send(.leave)
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.closed = true } }
    }
}

/// Static fixture link for catalog states: nothing is delivered.
@MainActor
final class DemoNullLink: SessionLink {
    var onEvent: ((SessionLinkEvent) -> Void)?
    nonisolated let previewSink: @Sendable (PreviewHeader, Data) -> Void = { _, _ in }
    func send(_ message: ControlMessage) {}
    func sendResource(assetID: AssetID, data: Data, from offset: Int) async -> Bool { true }
    func pause() {}
    func resume() {}
    func close() {}
}
#endif
