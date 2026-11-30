import Foundation
import Network
import Security
import Synchronization

/// Network parameters for the simplified local transport (ADR-0002): Bonjour + TCP + TLS 1.2 PSK.
/// The PSK is the single-use QR token, a pair secret, or a session resume key — never a constant.
enum TransportParameters {
    static let pskIdentity = "director-v1"

    static func make(psk: Data) -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 2
        tcp.keepaliveInterval = 2
        tcp.keepaliveCount = 6
        // Let TCP ride out multi-second peer-to-peer Wi-Fi stalls instead of dropping quickly.
        tcp.connectionDropTime = 20
        tcp.noDelay = true
        let tls = NWProtocolTLS.Options()
        let key = Secrets.hmac(Data(pskIdentity.utf8), key: psk)
        let keyData = key.withUnsafeBytes { DispatchData(bytes: $0) }
        let identityData = Data(pskIdentity.utf8).withUnsafeBytes { DispatchData(bytes: $0) }
        sec_protocol_options_add_pre_shared_key(tls.securityProtocolOptions, keyData as __DispatchData, identityData as __DispatchData)
        if let suite = tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256)) {
            sec_protocol_options_append_tls_ciphersuite(tls.securityProtocolOptions, suite)
        }
        let parameters = NWParameters(tls: tls, tcp: tcp)
        parameters.includePeerToPeer = true
        return parameters
    }
}

enum LinkEvent: Sendable {
    case ready
    case control(ControlEnvelope)
    case preview(PreviewHeader, Data)
    case chunk(AssetID, UInt64, Data)
    case closed
}

/// One authenticated connection with bounded framing and latest-wins preview sending.
final class PeerConnection: Sendable {
    let connection: NWConnection
    let epoch: UInt64
    private let queue = DispatchQueue(label: "director.peer")
    private struct State {
        var decoder = FrameDecoder()
        var previewInFlight = false
        var closed = false
        var lastReceived = ProcessInfo.processInfo.systemUptime
        var handler: (@Sendable (LinkEvent) -> Void)?
        /// While holding, events queue up until the next owner installs its handler (connector → session link).
        var holding = false
        var backlog: [LinkEvent] = []
    }
    private let state = Mutex(State())

    init(connection: NWConnection, epoch: UInt64, handshakeOnly: Bool) {
        self.connection = connection
        self.epoch = epoch
        state.withLock { $0.decoder.handshakeOnly = handshakeOnly }
    }

    var lastReceived: Double { state.withLock { $0.lastReceived } }

    /// The partner's address on the current path (used to dial it directly on reconnect).
    var remoteHost: NWEndpoint.Host? {
        if case .hostPort(let host, _)? = connection.currentPath?.remoteEndpoint { return host }
        return nil
    }
    var isClosed: Bool { state.withLock { $0.closed } }

    func start(handler: @escaping @Sendable (LinkEvent) -> Void) {
        let alreadyClosed = state.withLock { s -> Bool in
            s.handler = handler
            return s.closed
        }
        // Cancelled before it ever started: report closure instead of waiting for a timeout.
        if alreadyClosed {
            queue.async { handler(.closed) }
            return
        }
        connection.stateUpdateHandler = { [weak self] newState in
            guard let self else { return }
            switch newState {
            case .ready:
                self.emit(.ready)
                self.receive()
            case .failed, .cancelled:
                self.finish()
            case .waiting:
                // A waiting connection to a vanished peer never becomes ready on its own.
                break
            default:
                break
            }
        }
        if connection.state == .setup { connection.start(queue: queue) }
    }

    /// Adopt an already-started connection (listener side) and begin reading.
    func adopt(handler: @escaping @Sendable (LinkEvent) -> Void) {
        start(handler: handler)
    }

    func setAuthenticated() { state.withLock { $0.decoder.handshakeOnly = false } }

    /// Buffer events instead of delivering them until `replaceHandler` runs. Called on the connection queue.
    func hold() { state.withLock { $0.holding = true } }

    /// Install a new handler on the connection queue and deliver any held events to it first, in order.
    func replaceHandler(_ handler: @escaping @Sendable (LinkEvent) -> Void) {
        queue.async { [self] in
            let held = state.withLock { s -> [LinkEvent] in
                s.handler = handler
                s.holding = false
                defer { s.backlog = [] }
                return s.backlog
            }
            held.forEach(handler)
        }
    }

    private func emit(_ event: LinkEvent) {
        let handler = state.withLock { s -> (@Sendable (LinkEvent) -> Void)? in
            if s.holding {
                // Keep control/chunk/close events; cap buffered preview frames.
                if case .preview = event, s.backlog.count > 32 { return nil }
                s.backlog.append(event)
                return nil
            }
            return s.handler
        }
        handler?(event)
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                let result: Result<[WireFrame], Error> = self.state.withLock { s in
                    s.lastReceived = ProcessInfo.processInfo.systemUptime
                    return Result { try s.decoder.append(data) }
                }
                switch result {
                case .success(let frames):
                    for frame in frames { self.dispatch(frame) }
                case .failure:
                    self.cancel()
                    return
                }
            }
            if isComplete || error != nil {
                self.finish()
            } else {
                self.receive()
            }
        }
    }

    private func dispatch(_ frame: WireFrame) {
        switch frame.kind {
        case .control:
            guard let envelope = try? FrameCodec.decodeControl(frame.payload) else { return }
            guard envelope.protocolMajor == WireProtocol.major else {
                cancel()
                return
            }
            emit(.control(envelope))
        case .preview:
            if let (header, jpeg) = try? PreviewCodec.decode(frame.payload) { emit(.preview(header, jpeg)) }
        case .chunk:
            if let (asset, offset, data) = try? ChunkCodec.decode(frame.payload) { emit(.chunk(asset, offset, data)) }
        }
    }

    private func finish() {
        let shouldEmit = state.withLock { s -> Bool in
            if s.closed { return false }
            s.closed = true
            return true
        }
        guard shouldEmit else { return }
        // Release the socket on failure/EOF too, not only on explicit cancel.
        connection.cancel()
        emit(.closed)
    }

    func send(_ message: ControlMessage) {
        guard !isClosed, let data = try? FrameCodec.encodeControl(ControlEnvelope(connectionEpoch: epoch, message: message)) else { return }
        connection.send(content: data, completion: .contentProcessed { _ in })
    }

    /// Drops the frame if the previous preview has not been handed to the network yet (latest wins).
    func sendPreview(_ header: PreviewHeader, _ jpeg: Data) {
        let go = state.withLock { s -> Bool in
            if s.previewInFlight || s.closed { return false }
            s.previewInFlight = true
            return true
        }
        guard go, let frame = try? PreviewCodec.encode(header: header, jpeg: jpeg) else {
            if go { state.withLock { $0.previewInFlight = false } }
            return
        }
        connection.send(content: FrameCodec.encode(frame), completion: .contentProcessed { [weak self] _ in
            self?.state.withLock { $0.previewInFlight = false }
        })
    }

    /// Reliable chunked resource send with backpressure: each chunk waits for the previous one.
    /// `start` resumes a transfer the receiver already partly has.
    func sendResource(assetID: AssetID, data: Data, from start: Int = 0) async -> Bool {
        var offset = max(0, min(start, data.count))
        while offset < data.count {
            if isClosed { return false }
            let end = min(offset + WireProtocol.chunkSize, data.count)
            let frame = ChunkCodec.encode(assetID: assetID, offset: UInt64(offset), data: data.subdata(in: offset..<end))
            let ok = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                connection.send(content: FrameCodec.encode(frame), completion: .contentProcessed { error in
                    cont.resume(returning: error == nil)
                })
            }
            if !ok { return false }
            offset = end
        }
        return true
    }

    func cancel() {
        finish()
    }
}
