import Foundation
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
    func sendResource(assetID: AssetID, data: Data) async -> Bool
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
    private var epoch: UInt64 = 1
    private var droppedAt: Date?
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
        let id = ObjectIdentifier(connection)
        connection.replaceHandler { [weak self] event in
            Task { @MainActor in self?.handle(event, from: id) }
        }
    }

    private func handle(_ event: LinkEvent, from id: ObjectIdentifier) {
        guard let current = slot.current, ObjectIdentifier(current) == id else { return }
        switch event {
        case .control(let envelope):
            switch envelope.message {
            case .ping(let sent): current.send(.pong(echo: sent))
            case .pong: break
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
                guard let connection = self.slot.current, !connection.isClosed else { continue }
                connection.send(.ping(sent: ProcessInfo.processInfo.systemUptime))
                if ProcessInfo.processInfo.systemUptime - connection.lastReceived > 3, !self.paused {
                    connection.cancel()
                }
            }
        }
    }

    private func connectionDropped() {
        guard !closed else { return }
        slot.set(nil)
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
            if case .hello(let peer, let hello) = event {
                guard hello.peerID == self.remotePeer, hello.sessionID == self.sessionID, case .resume = hello.purpose else {
                    peer.send(.reject(.unknownSession)); peer.cancel(); return
                }
                // A newer connection replaces the old one; never two concurrent connections for one peer.
                self.slot.current?.cancel()
                self.epoch += 1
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

    func retryNow() {
        guard !isHost, slot.current == nil else { return }
        reconnectTask?.cancel()
        reconnectTask = nil
        startReconnect()
    }

    private func startReconnect() {
        guard reconnectTask == nil else { return }
        reconnectTask = Task { [weak self] in
            let delays: [Double] = [0.5, 1, 2, 4, 8]
            var attempt = 0
            while !Task.isCancelled {
                guard let self, !self.closed else { return }
                if self.paused { try? await Task.sleep(for: .seconds(1)); continue }
                let hello = Hello(protocolMajor: WireProtocol.major, protocolMinor: WireProtocol.minor, peerID: self.localPeer,
                                  name: self.localName, sessionID: self.sessionID,
                                  purpose: .resume(lastSequence: self.lastSequenceProvider()), capabilities: Capabilities())
                self.epoch += 1
                do {
                    let (peer, reply) = try await PSKConnector.connect(serviceName: self.serviceName, psk: self.resumeKey, hello: hello,
                                                                       epoch: self.epoch, timeout: .seconds(6))
                    if case .resumed = reply {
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

    func send(_ message: ControlMessage) { slot.current?.send(message) }

    func sendResource(assetID: AssetID, data: Data) async -> Bool {
        guard let connection = slot.current else { return false }
        return await connection.sendResource(assetID: assetID, data: data)
    }

    func pause() {
        paused = true
        send(.paused)
    }

    func resume() {
        paused = false
        if slot.current == nil { if !isHost { retryNow() } } else { send(.resumed) }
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
