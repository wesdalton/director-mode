import Foundation
import Network
import Observation

/// Remembered-partner availability (§11.4), adapted to TLS-PSK (ADR-0002).
///
/// Each phone advertises one Bonjour instance per remembered partner. The instance name is a
/// rotating HMAC of the pair secret, so only that partner can recognise it, and the listener only
/// completes TLS for a client holding the same pair secret. Pair still requires Accept on the other phone.
@MainActor
@Observable
final class AvailabilityService {
    private(set) var available: Set<PeerID> = []
    @ObservationIgnored private var listeners: [PeerID: PSKListener] = [:]
    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var discoveredNames: Set<String> = []
    @ObservationIgnored private var peers: [PeerSummary] = []
    @ObservationIgnored private var localPeer = PeerID()
    @ObservationIgnored private var rotateTask: Task<Void, Never>?
    @ObservationIgnored var onInvite: ((PeerConnection, Hello, PeerID, String) -> Void)?
    private(set) var isRunning = false

    static let maxPeers = 4
    static let bucketSeconds = 600.0

    static func bucket(_ date: Date = Date()) -> Int { Int(date.timeIntervalSince1970 / bucketSeconds) }

    static func serviceName(secret: Data, host: PeerID, bucket: Int) -> String {
        let mac = Secrets.hmac(Data("avail|\(bucket)|\(host)".utf8), key: secret)
        return "d" + mac.prefix(7).map { String(format: "%02x", $0) }.joined()
    }

    static func psk(secret: Data) -> Data { Secrets.hmac(Data("pair-psk-v1".utf8), key: secret) }

    func start(peers: [PeerSummary], localPeer: PeerID) {
        let eligible = Array(peers.filter { LocalIdentity.pairSecret(for: $0.id) != nil }.prefix(Self.maxPeers))
        // Do not trigger the local-network prompt just to populate an empty Recent list.
        guard !eligible.isEmpty else { stop(); return }
        if isRunning, eligible.map(\.id) == self.peers.map(\.id) { return }
        stop()
        self.peers = eligible
        self.localPeer = localPeer
        isRunning = true
        startListeners()
        startBrowser()
        rotateTask = Task { [weak self] in
            while !Task.isCancelled {
                let next = Double(Self.bucket() + 1) * Self.bucketSeconds - Date().timeIntervalSince1970
                try? await Task.sleep(for: .seconds(max(1, next)))
                guard let self, self.isRunning else { return }
                self.listeners.values.forEach { $0.stop() }
                self.listeners.removeAll()
                self.startListeners()
                self.recompute()
            }
        }
    }

    private func startListeners() {
        let bucket = Self.bucket()
        for peer in peers {
            guard let secret = LocalIdentity.pairSecret(for: peer.id) else { continue }
            let name = Self.serviceName(secret: secret, host: localPeer, bucket: bucket)
            let listener = PSKListener(serviceName: name, psk: Self.psk(secret: secret))
            let peerID = peer.id
            listener.onEvent = { [weak self] event in
                guard case .hello(let connection, let hello) = event else { return }
                guard hello.peerID == peerID, case .pairInvite = hello.purpose else {
                    connection.send(.reject(.declined)); connection.cancel(); return
                }
                self?.onInvite?(connection, hello, peerID, name + "r")
            }
            listener.start()
            listeners[peer.id] = listener
        }
    }

    private func startBrowser() {
        let parameters = NWParameters()
        parameters.includePeerToPeer = true
        let browser = NWBrowser(for: .bonjour(type: WireProtocol.bonjourType, domain: nil), using: parameters)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let names = Set(results.compactMap { result -> String? in
                if case .service(let name, _, _, _) = result.endpoint { return name }
                return nil
            })
            Task { @MainActor in
                self?.discoveredNames = names
                self?.recompute()
            }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    private func recompute() {
        let bucket = Self.bucket()
        var result = Set<PeerID>()
        for peer in peers {
            guard let secret = LocalIdentity.pairSecret(for: peer.id) else { continue }
            let candidates = [bucket, bucket - 1].map { Self.serviceName(secret: secret, host: peer.id, bucket: $0) }
            if candidates.contains(where: discoveredNames.contains) { result.insert(peer.id) }
        }
        available = result
    }

    /// Ask a remembered partner to start a session; waits for their Accept/Decline.
    func invite(_ peer: PeerID, proposedRole: SessionRole, hello: Hello) async throws -> (PeerConnection, ControlMessage, String) {
        guard let secret = LocalIdentity.pairSecret(for: peer) else { throw PairingError.connectionFailed }
        let bucket = Self.bucket()
        let names = [bucket, bucket - 1].map { Self.serviceName(secret: secret, host: peer, bucket: $0) }
        guard let name = names.first(where: discoveredNames.contains) else { throw PairingError.connectionFailed }
        let (connection, reply) = try await PSKConnector.connect(serviceName: name, psk: Self.psk(secret: secret), hello: hello, timeout: .seconds(40))
        return (connection, reply, name + "r")
    }

    func stop() {
        rotateTask?.cancel()
        listeners.values.forEach { $0.stop() }
        listeners.removeAll()
        browser?.cancel()
        browser = nil
        available = []
        isRunning = false
    }
}

/// History galleries have no peer connection; export is local-only and partner actions are unavailable.
@MainActor
final class OfflineLink: SessionLink {
    var onEvent: ((SessionLinkEvent) -> Void)?
    nonisolated let previewSink: @Sendable (PreviewHeader, Data) -> Void = { _, _ in }
    func send(_ message: ControlMessage) {}
    func sendResource(assetID: AssetID, data: Data, from offset: Int) async -> Bool { false }
    func pause() {}
    func resume() {}
    func close() {}
}
