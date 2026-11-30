import Foundation
import Network
import Observation

enum SessionLinkEvent {
    case control(ControlMessage)
    case preview(PreviewHeader, Data)
    case chunk(AssetID, UInt64, Data)
    case quality(LinkQuality)
    case resumed
}

/// Session-facing transport. Live and demo implementations are separate types (§17.1).
@MainActor
protocol SessionLink: AnyObject {
    var onEvent: ((SessionLinkEvent) -> Void)? { get set }
    /// Callable from the camera video queue.
    nonisolated var previewSink: @Sendable (PreviewHeader, Data) -> Void { get }
    func send(_ message: ControlMessage)
    func sendResource(assetID: AssetID, data: Data, from offset: Int) async -> Bool
    func pause()
    func resume()
    func close()
}

/// Live link over one authenticated PeerConnection, with heartbeat and resume (§11.6).
@MainActor
final class LiveSessionLink: SessionLink {
    var onEvent: ((SessionLinkEvent) -> Void)?
    nonisolated let previewSink: @Sendable (PreviewHeader, Data) -> Void

    private let slot: ConnectionSlot
    private let isHost: Bool
    private let serviceName: String
    private let resumeKey: Data
    private let sessionID: SessionID
    private let localPeer: PeerID
    private let remotePeer: PeerID
    private let localName: String
    private var resumeListener: PSKListener?
    private var heartbeatTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var closed = false
    private var paused = false
    /// Partner reported it is backgrounded; its silence is expected, so don't cut the link for it.
    private var remotePaused = false
    /// Partner explicitly left; never try to reconnect.
    private var remoteLeft = false
    private var reconnectGeneration = 0
    private var epoch: UInt64 = 1
    private var droppedAt: Date?
    /// The partner's address and resume port, learned while connected; a reconnect dials these first.
    private var partnerHost: NWEndpoint.Host?
    private var partnerResumePort: UInt16?
    private var reportedSlow = false
    /// No bytes for this long: tell the UI the link is slow, but keep it.
    static let slowAfter: Double = 3
    /// No bytes for this long: give up on this connection and reconnect.
    static let dropAfter: Double = 15
    var lastSequenceProvider: () -> UInt64 = { 0 }

    init(connection: PeerConnection, isHost: Bool, serviceName: String, resumeKey: Data, sessionID: SessionID,
         localPeer: PeerID, remotePeer: PeerID, localName: String) {
        let slot = ConnectionSlot()
        self.slot = slot
        self.isHost = isHost
        self.serviceName = serviceName
        self.resumeKey = resumeKey
        self.sessionID = sessionID
        self.localPeer = localPeer
        self.remotePeer = remotePeer
        self.localName = localName
        previewSink = { header, jpeg in slot.current?.sendPreview(header, jpeg) }
        attach(connection)
        if isHost { startResumeListener() }
        startHeartbeat()
    }

    private func attach(_ connection: PeerConnection) {
        connection.setAuthenticated()
        slot.set(connection)
        connection.replaceHandler { [weak self, weak connection] event in
            Task { @MainActor in
                guard let connection else { return }
                self?.handle(event, from: connection)
            }
        }
        // Re-announce our own pause state on every new connection.
        if paused { connection.send(.paused) }
        if let host = connection.remoteHost { partnerHost = host }
        if isHost, let port = resumeListener?.port { connection.send(.resumeHint(port: port)) }
        reportedSlow = false
        if connection.isClosed { connectionDropped() }
    }

    private func handle(_ event: LinkEvent, from connection: PeerConnection) {
        guard let current = slot.current, current === connection else { return }
        switch event {
        case .control(let envelope):
            switch envelope.message {
            case .ping(let sent): current.send(.pong(echo: sent))
            case .pong: break
            case .paused:
                remotePaused = true
                onEvent?(.control(.paused))
            case .resumed:
                remotePaused = false
                onEvent?(.control(.resumed))
            case .resumeHint(let port):
                partnerResumePort = port
            case .leave:
                remoteLeft = true
                reconnectTask?.cancel()
                reconnectTask = nil
                onEvent?(.control(.leave))
            default: onEvent?(.control(envelope.message))
            }
        case .preview(let header, let data): onEvent?(.preview(header, data))
        case .chunk(let asset, let offset, let data): onEvent?(.chunk(asset, offset, data))
        case .closed: connectionDropped()
        case .ready: break
        }
    }

    private func startHeartbeat() {
        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !self.closed else { return }
                guard let connection = self.slot.current else { continue }
                if connection.isClosed {
                    self.connectionDropped()
                    continue
                }
                connection.send(.ping(sent: ProcessInfo.processInfo.systemUptime))
                guard !self.paused, !self.remotePaused else { continue }
                // Peer-to-peer Wi-Fi often stalls for a few seconds, especially while a photo is moving.
                // Report "slow" early, but only drop a connection that stays silent much longer.
                let silent = ProcessInfo.processInfo.systemUptime - connection.lastReceived
                if silent > Self.dropAfter {
                    connection.cancel()
                } else if silent > Self.slowAfter, !self.reportedSlow {
                    self.reportedSlow = true
                    self.onEvent?(.quality(.slow))
                } else if silent <= 1.5, self.reportedSlow {
                    self.reportedSlow = false
                    self.onEvent?(.quality(.connected))
                }
            }
        }
    }

    private func connectionDropped() {
        guard !closed else { return }
        slot.set(nil)
        // After an explicit leave the partner's listener is gone; keep the "left" state instead of reconnecting.
        guard !remoteLeft else { return }
        if droppedAt == nil { droppedAt = Date() }
        onEvent?(.quality(.reconnecting))
        if !isHost { startReconnect() }
        startUnreachableTimer()
    }

    private func startUnreachableTimer() {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard let self, !self.closed, self.slot.current == nil, let dropped = self.droppedAt,
                  Date().timeIntervalSince(dropped) >= 29 else { return }
            self.onEvent?(.quality(.unreachable))
        }
    }

    private func startResumeListener() {
        let listener = PSKListener(serviceName: serviceName, psk: resumeKey)
        listener.onEvent = { [weak self] event in
            guard let self else { return }
            if case .ready = event, let port = self.resumeListener?.port {
                self.slot.current?.send(.resumeHint(port: port))
                return
            }
            if case .failed = event {
                // iOS can reclaim a suspended app's listener; re-register so the joiner can come back.
                self.restartResumeListener(after: .seconds(1))
                return
            }
            if case .hello(let peer, let hello) = event {
                guard hello.peerID == self.remotePeer, hello.sessionID == self.sessionID, case .resume = hello.purpose else {
                    peer.send(.reject(.unknownSession)); peer.cancel(); return
                }
                // A newer connection replaces the old one; never two concurrent connections for one peer.
                self.slot.current?.cancel()
                self.epoch += 1
                self.remotePaused = false
                self.attach(peer)
                peer.send(.resumed)
                self.droppedAt = nil
                self.onEvent?(.quality(.connected))
                self.onEvent?(.resumed)
            }
        }
        listener.start()
        resumeListener = listener
    }

    private func restartResumeListener(after delay: Duration) {
        resumeListener?.stop()
        resumeListener = nil
        Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !self.closed, self.resumeListener == nil else { return }
            self.startResumeListener()
        }
    }

    /// Retry: the joiner reconnects now; the host re-registers its resume listener.
    func retryNow() {
        guard !closed, !remoteLeft, slot.current == nil else { return }
        if isHost {
            restartResumeListener(after: .zero)
            return
        }
        reconnectTask?.cancel()
        reconnectTask = nil
        startReconnect()
    }

    var partnerHasLeft: Bool { remoteLeft }

    private func startReconnect() {
        guard reconnectTask == nil, !remoteLeft else { return }
        reconnectGeneration += 1
        let generation = reconnectGeneration
        reconnectTask = Task { [weak self] in
            let delays: [Double] = [0.3, 0.5, 1, 2, 3]
            var attempt = 0
            while !Task.isCancelled {
                guard let self, !self.closed else { return }
                if self.paused { try? await Task.sleep(for: .seconds(1)); continue }
                let hello = Hello(protocolMajor: WireProtocol.major, protocolMinor: WireProtocol.minor, peerID: self.localPeer,
                                  name: self.localName, sessionID: self.sessionID,
                                  purpose: .resume(lastSequence: self.lastSequenceProvider()), capabilities: Capabilities())
                self.epoch += 1
                do {
                    let (peer, reply) = try await self.dialPartner(hello: hello)
                    // The link may have closed, or a newer attempt replaced this one, while we waited.
                    guard !Task.isCancelled, !self.closed, generation == self.reconnectGeneration, self.slot.current == nil else {
                        peer.cancel()
                        return
                    }
                    if case .resumed = reply {
                        self.remotePaused = false
                        self.attach(peer)
                        self.droppedAt = nil
                        self.reconnectTask = nil
                        self.onEvent?(.quality(.connected))
                        self.onEvent?(.resumed)
                        return
                    }
                    peer.cancel()
                } catch {}
                let delay = delays[min(attempt, delays.count - 1)]
                attempt += 1
                try? await Task.sleep(for: .seconds(delay))
            }
        }
    }

    /// Dial the partner's last known address first (fast, no Bonjour lookup); fall back to Bonjour.
    private func dialPartner(hello: Hello) async throws -> (PeerConnection, ControlMessage) {
        if let host = partnerHost, let rawPort = partnerResumePort, let port = NWEndpoint.Port(rawValue: rawPort) {
            if let direct = try? await PSKConnector.connect(endpoint: .hostPort(host: host, port: port), psk: resumeKey,
                                                            hello: hello, epoch: epoch, timeout: .seconds(3)) {
                return direct
            }
            try Task.checkCancellation()
        }
        return try await PSKConnector.connect(serviceName: serviceName, psk: resumeKey, hello: hello, epoch: epoch, timeout: .seconds(6))
    }

    func send(_ message: ControlMessage) { slot.current?.send(message) }

    func sendResource(assetID: AssetID, data: Data, from offset: Int) async -> Bool {
        guard let connection = slot.current else { return false }
        return await connection.sendResource(assetID: assetID, data: data, from: offset)
    }

    func pause() {
        paused = true
        send(.paused)
    }

    func resume() {
        paused = false
        if slot.current == nil {
            if isHost { restartResumeListener(after: .milliseconds(200)) } else { retryNow() }
        } else {
            send(.resumed)
        }
    }

    func close() {
        guard !closed else { return }
        send(.leave)
        closed = true
        heartbeatTask?.cancel()
        reconnectTask?.cancel()
        resumeListener?.stop()
        let connection = slot.current
        slot.set(nil)
        // Let the leave message flush before tearing down.
        Task {
            try? await Task.sleep(for: .milliseconds(300))
            connection?.cancel()
        }
    }
}
