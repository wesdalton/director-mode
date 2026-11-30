import Foundation
import Network
import Observation
import Synchronization
import UIKit

enum PairingError: Error, Equatable {
    case timeout
    case rejected(RejectReason)
    case connectionFailed
    case localNetworkDenied
    case listenerFailed
}

/// Sendable holder so callbacks from Network queues can reach the current connection.
final class ConnectionSlot: Sendable {
    private let value = Mutex<PeerConnection?>(nil)
    func set(_ connection: PeerConnection?) { value.withLock { $0 = connection } }
    var current: PeerConnection? { value.withLock { $0 } }
}

/// Bonjour listener that accepts exactly one authenticated client for a pre-shared key.
/// Used for QR invitations, remembered-partner availability and session resume.
@MainActor
final class PSKListener {
    enum Event {
        case ready
        case failed(PairingError)
        case hello(PeerConnection, Hello)
    }

    let serviceName: String
    private let psk: Data
    private var listener: NWListener?
    private var pending: [PeerConnection] = []
    private var nextEpoch: UInt64 = 1
    var onEvent: ((Event) -> Void)?
    /// The port the listener is bound to once ready.
    var port: UInt16? { listener?.port?.rawValue }

    init(serviceName: String, psk: Data) {
        self.serviceName = serviceName
        self.psk = psk
    }

    func start() {
        do {
            let listener = try NWListener(service: NWListener.Service(name: serviceName, type: WireProtocol.bonjourType),
                                          using: TransportParameters.make(psk: psk))
            listener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    switch state {
                    case .ready: self?.onEvent?(.ready)
                    case .failed(let error):
                        if case .dns(let code) = error, code == -65555 { self?.onEvent?(.failed(.localNetworkDenied)) } else { self?.onEvent?(.failed(.listenerFailed)) }
                    case .waiting:
                        self?.onEvent?(.failed(.localNetworkDenied))
                    default: break
                    }
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor in self?.accept(connection) }
            }
            listener.start(queue: .main)
            self.listener = listener
        } catch {
            onEvent?(.failed(.listenerFailed))
        }
    }

    private func accept(_ connection: NWConnection) {
        // Bound concurrent unauthenticated attempts.
        guard pending.count < 4 else { connection.cancel(); return }
        let peer = PeerConnection(connection: connection, epoch: nextEpoch, handshakeOnly: true)
        nextEpoch += 1
        pending.append(peer)
        peer.start { [weak self, weak peer] event in
            Task { @MainActor in
                guard let self, let peer else { return }
                switch event {
                case .control(let envelope):
                    // Only an unauthenticated, still-pending connection is policed here; once a hello
                    // was handed off, late events from this closure must not touch the new owner's connection.
                    guard self.pending.contains(where: { $0 === peer }) else { return }
                    if case .hello(let hello) = envelope.message {
                        self.pending.removeAll { $0 === peer }
                        self.onEvent?(.hello(peer, hello))
                    } else {
                        peer.cancel()
                    }
                case .closed:
                    self.pending.removeAll { $0 === peer }
                default:
                    break
                }
            }
        }
        // Short authentication window so idle connections can't hold the slots.
        Task { @MainActor [weak self, weak peer] in
            try? await Task.sleep(for: .seconds(3))
            guard let self, let peer, self.pending.contains(where: { $0 === peer }) else { return }
            peer.send(.reject(.authTimeout))
            peer.cancel()
            self.pending.removeAll { $0 === peer }
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        pending.forEach { $0.cancel() }
        pending.removeAll()
    }
}

/// Joining side: resolve the Bonjour service, authenticate with TLS-PSK, exchange hello/welcome.
enum PSKConnector {
    static func connect(serviceName: String, psk: Data, hello: Hello, epoch: UInt64 = 1, timeout: Duration = .seconds(10)) async throws -> (PeerConnection, ControlMessage) {
        let endpoint = NWEndpoint.service(name: serviceName, type: WireProtocol.bonjourType, domain: "local.", interface: nil)
        return try await connect(endpoint: endpoint, psk: psk, hello: hello, epoch: epoch, timeout: timeout)
    }

    /// Same handshake against a known address (no Bonjour lookup).
    static func connect(endpoint: NWEndpoint, psk: Data, hello: Hello, epoch: UInt64 = 1, timeout: Duration = .seconds(10)) async throws -> (PeerConnection, ControlMessage) {
        try Task.checkCancellation()
        let connection = NWConnection(to: endpoint, using: TransportParameters.make(psk: psk))
        // The server proved the PSK during TLS, so the client side needs no handshake-only limits.
        let peer = PeerConnection(connection: connection, epoch: epoch, handshakeOnly: false)
        let box = ReplyBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<(PeerConnection, ControlMessage), Error>) in
                box.install(cont)
                peer.start { [weak peer] event in
                    guard let peer else { return }
                    switch event {
                    case .ready:
                        peer.send(.hello(hello))
                    case .control(let envelope):
                        switch envelope.message {
                        case .welcome, .reject, .snapshot, .resumed:
                            // Everything after the reply is buffered for the session link, not dropped.
                            peer.hold()
                            box.resume(.success((peer, envelope.message)))
                        default:
                            break
                        }
                    case .closed:
                        box.resume(.failure(PairingError.connectionFailed))
                    default:
                        break
                    }
                }
                Task { [weak peer] in
                    try? await Task.sleep(for: timeout)
                    if box.resume(.failure(PairingError.timeout)) { peer?.cancel() }
                }
            }
        } onCancel: {
            box.resume(.failure(CancellationError()))
            peer.cancel()
        }
    }

    private final class ReplyBox: Sendable {
        private let cont = Mutex<CheckedContinuation<(PeerConnection, ControlMessage), Error>?>(nil)
        func install(_ c: CheckedContinuation<(PeerConnection, ControlMessage), Error>) { cont.withLock { $0 = c } }
        @discardableResult
        func resume(_ result: Result<(PeerConnection, ControlMessage), Error>) -> Bool {
            guard let c = cont.withLock({ value -> CheckedContinuation<(PeerConnection, ControlMessage), Error>? in
                defer { value = nil }
                return value
            }) else { return false }
            c.resume(with: result)
            return true
        }
    }
}

/// QR invitation host: rotates a 120-second single-use token and its Bonjour instance (§7.2).
@MainActor
@Observable
final class InvitationHost {
    enum Status: Equatable { case starting, waiting, connecting, failed(PairingError) }

    private(set) var invitation: Invitation
    private(set) var status: Status = .starting
    private(set) var qrImage: UIImage?
    @ObservationIgnored private var listener: PSKListener?
    @ObservationIgnored private var token = Data()
    @ObservationIgnored private var createdAt = ProcessInfo.processInfo.systemUptime
    @ObservationIgnored private var consumed = false
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored var onAuthenticated: ((PeerConnection, Hello, Invitation) -> Void)?
    let localPeer: PeerID
    private(set) var role: SessionRole

    init(localPeer: PeerID, role: SessionRole) {
        self.localPeer = localPeer
        self.role = role
        invitation = Invitation(v: 1, sessionID: SessionID(), serviceName: "", hostPeerID: localPeer, token: "", expiresAt: .now, starterRole: role)
    }

    func start() { rotate() }

    func setRole(_ newRole: SessionRole) {
        guard newRole != role else { return }
        role = newRole
        rotate()
    }

    /// Replace the token, QR and listener; the previous invitation stops working immediately.
    func rotate() {
        listener?.stop()
        consumed = false
        token = Secrets.random(32)
        createdAt = ProcessInfo.processInfo.systemUptime
        let name = "director-" + Base64URL.encode(Secrets.random(9)).lowercased().replacingOccurrences(of: "_", with: "x").replacingOccurrences(of: "-", with: "y")
        invitation = Invitation(v: Invitation.version, sessionID: SessionID(), serviceName: name, hostPeerID: localPeer,
                                token: Base64URL.encode(token), expiresAt: Date().addingTimeInterval(Invitation.lifetime), starterRole: role)
        qrImage = QRCodeImage.make(invitation.urlString)
        #if DIRECTOR_DEMO
        LiveSmokeHarness.writeInvitation(invitation.urlString)
        #endif
        status = .starting
        let listener = PSKListener(serviceName: name, psk: token)
        listener.onEvent = { [weak self] event in self?.handle(event) }
        listener.start()
        self.listener = listener
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Invitation.lifetime))
            guard !Task.isCancelled else { return }
            self?.rotate()
        }
    }

    private func handle(_ event: PSKListener.Event) {
        switch event {
        case .ready:
            if status != .connecting { status = .waiting }
        case .failed(let error):
            status = .failed(error)
        case .hello(let peer, let hello):
            guard case .invitation(let presented) = hello.purpose,
                  let presentedData = Base64URL.decode(presented),
                  Secrets.constantTimeEqual(presentedData, token) else {
                peer.send(.reject(.invitationUsed)); peer.cancel(); return
            }
            guard hello.protocolMajor == WireProtocol.major else {
                peer.send(.reject(.unsupportedVersion)); peer.cancel(); return
            }
            // A joiner can't claim this phone's own identity or a different invitation's session.
            guard hello.peerID != localPeer, hello.sessionID == invitation.sessionID else {
                peer.send(.reject(.invitationUsed)); peer.cancel(); return
            }
            // Host-side monotonic lifetime check; client clocks are not trusted.
            guard ProcessInfo.processInfo.systemUptime - createdAt <= Invitation.lifetime + 5 else {
                peer.send(.reject(.invitationExpired)); peer.cancel(); return
            }
            guard !consumed else { peer.send(.reject(.sessionFull)); peer.cancel(); return }
            consumed = true
            status = .connecting
            refreshTask?.cancel()
            onAuthenticated?(peer, hello, invitation)
        }
    }

    func cancel() {
        refreshTask?.cancel()
        listener?.stop()
        listener = nil
        consumed = true
    }

    /// Stop advertising after the session is established (the session link owns the connection).
    func finish() {
        refreshTask?.cancel()
        listener?.stop()
        listener = nil
    }
}
