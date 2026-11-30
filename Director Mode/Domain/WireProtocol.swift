import Foundation

enum WireProtocol {
    static let major: UInt16 = 1
    static let minor: UInt16 = 0
    static let bonjourType = "_director._tcp"
    /// Large enough for a full-session snapshot (~1 KB per shot) with headroom.
    static let maxControlBytes = 448 * 1024
    static let maxPreviewBytes = 512 * 1024
    static let chunkSize = 64 * 1024
    static let maxChunkFrameBytes = chunkSize + 64
    static let maxOriginalBytes = 64 * 1024 * 1024
    static let maxReviewBytes = 8 * 1024 * 1024
    static let maxHandshakeBytes = 4 * 1024
}

struct TransferProgress: Codable, Sendable, Equatable {
    var assetID: AssetID
    var received: UInt64
}

struct Capabilities: Codable, Sendable, Equatable {
    var previewCodec = "jpeg"
    var maxOriginalBytes = WireProtocol.maxOriginalBytes
    var canExportToPhotos = true
}

enum HelloPurpose: Codable, Sendable, Equatable {
    /// Joining from a scanned QR code; the token is also the TLS pre-shared key.
    case invitation(token: String)
    /// Remembered partner asking to start a session; the inviter proposes its own role.
    case pairInvite(proposedRole: SessionRole)
    /// Reconnecting to an existing session.
    case resume(lastSequence: UInt64)
}

struct Hello: Codable, Sendable, Equatable {
    var protocolMajor: UInt16
    var protocolMinor: UInt16
    var peerID: PeerID
    var name: String
    var sessionID: SessionID?
    var purpose: HelloPurpose
    var capabilities: Capabilities
}

struct Welcome: Codable, Sendable, Equatable {
    var state: SessionState
    var hostPeerID: PeerID
    /// Pair-specific secret for later remembered-partner sessions (base64url, 32 bytes).
    var pairSecret: String
    /// Session-scoped resume key (base64url, 32 bytes).
    var resumeKey: String
}

enum RejectReason: String, Codable, Sendable, Error {
    case unsupportedVersion
    case invitationUsed
    case invitationExpired
    case sessionFull
    case declined
    case busy
    case unknownSession
    case authTimeout
}

struct CommandEnvelope: Codable, Sendable, Equatable {
    var operationID: OperationID
    var expectedSequence: UInt64
    var command: SessionCommand
}

enum ControlMessage: Codable, Sendable, Equatable {
    case hello(Hello)
    case welcome(Welcome)
    case reject(RejectReason)
    case command(CommandEnvelope)
    case commandResult(operationID: OperationID, outcome: CommandOutcome)
    case event(CommittedEvent)
    case snapshot(SessionState)
    case replayRequest(afterSequence: UInt64)
    case guidance(GuidanceSnapshot)
    case guidanceCleared
    case mediaManifest(shotID: ShotID, media: MediaDescriptor)
    case durableReceipt(assetID: AssetID, sha256: String)
    /// The receiver couldn't commit this asset; the sender should resend it.
    case mediaNack(assetID: AssetID)
    /// Host → joiner: the port of the host's resume listener, so a reconnect can dial it directly.
    case resumeHint(port: UInt16)
    /// Receiver → sender after a reconnect: bytes already received per unfinished asset.
    case transferProgress([TransferProgress])
    case exportRequest(ExportRequest)
    case exportConsent(batchID: BatchID, accepted: Bool)
    case exportReceipt(ExportReceipt)
    case profileUpdate(name: String)
    case ping(sent: Double)
    case pong(echo: Double)
    case paused
    case resumed
    case leave
    /// Remembered-partner invitation answer (host → inviter) while the invited user decides.
    case inviteWaiting
}

struct ControlEnvelope: Codable, Sendable, Equatable {
    var protocolMajor: UInt16 = WireProtocol.major
    var protocolMinor: UInt16 = WireProtocol.minor
    var connectionEpoch: UInt64
    var messageID: UUID = UUID()
    var message: ControlMessage
}

/// Binary frame kinds on the single authenticated connection.
enum FrameKind: UInt8, Sendable {
    case control = 1
    case preview = 2
    case chunk = 3

    var maxPayload: Int {
        switch self {
        case .control: WireProtocol.maxControlBytes
        case .preview: WireProtocol.maxPreviewBytes
        case .chunk: WireProtocol.maxChunkFrameBytes
        }
    }
}

struct WireFrame: Sendable, Equatable {
    var kind: FrameKind
    var payload: Data
}

enum FrameError: Error, Equatable {
    case unknownKind(UInt8)
    case oversized(kind: UInt8, length: Int)
    case malformed
}

/// 4-byte big-endian length (kind + payload), 1-byte kind, payload.
enum FrameCodec {
    static func encode(_ frame: WireFrame) -> Data {
        var data = Data(capacity: frame.payload.count + 5)
        let length = UInt32(frame.payload.count + 1)
        data.append(contentsOf: [UInt8(length >> 24 & 0xff), UInt8(length >> 16 & 0xff), UInt8(length >> 8 & 0xff), UInt8(length & 0xff)])
        data.append(frame.kind.rawValue)
        data.append(frame.payload)
        return data
    }

    static func encodeControl(_ envelope: ControlEnvelope) throws -> Data {
        let json = try WireCoding.encoder.encode(envelope)
        guard json.count <= WireProtocol.maxControlBytes else { throw FrameError.oversized(kind: 1, length: json.count) }
        return encode(WireFrame(kind: .control, payload: json))
    }

    static func decodeControl(_ payload: Data) throws -> ControlEnvelope {
        try WireCoding.decoder.decode(ControlEnvelope.self, from: payload)
    }
}

/// Incremental decoder: a stream read is not necessarily a whole message.
struct FrameDecoder: Sendable {
    private var buffer = Data()
    var maxBuffered = WireProtocol.maxPreviewBytes + 16
    /// Before authentication only small control frames are accepted.
    var handshakeOnly = false

    mutating func append(_ data: Data) throws -> [WireFrame] {
        buffer.append(data)
        var frames: [WireFrame] = []
        while buffer.count >= 5 {
            let b = [UInt8](buffer.prefix(5))
            let length = Int(b[0]) << 24 | Int(b[1]) << 16 | Int(b[2]) << 8 | Int(b[3])
            guard length >= 1 else { throw FrameError.malformed }
            guard let kind = FrameKind(rawValue: b[4]) else { throw FrameError.unknownKind(b[4]) }
            let payloadLength = length - 1
            let limit = handshakeOnly ? WireProtocol.maxHandshakeBytes : kind.maxPayload
            if handshakeOnly && kind != .control { throw FrameError.unknownKind(b[4]) }
            guard payloadLength <= limit else { throw FrameError.oversized(kind: b[4], length: payloadLength) }
            guard buffer.count >= 4 + length else { break }
            let start = buffer.startIndex + 5
            let payload = Data(buffer[start..<(start + payloadLength)])
            buffer.removeFirst(4 + length)
            frames.append(WireFrame(kind: kind, payload: payload))
        }
        if buffer.count > maxBuffered { throw FrameError.malformed }
        return frames
    }
}

struct PreviewHeader: Codable, Sendable, Equatable {
    var mediaEpoch: UInt32
    var frameID: UInt64
    /// Sender monotonic seconds at capture.
    var captureTime: Double
    var width: Int
    var height: Int
}

enum PreviewCodec {
    static func encode(header: PreviewHeader, jpeg: Data) throws -> WireFrame {
        let headerData = try WireCoding.encoder.encode(header)
        var payload = Data()
        let n = UInt16(headerData.count)
        payload.append(contentsOf: [UInt8(n >> 8), UInt8(n & 0xff)])
        payload.append(headerData)
        payload.append(jpeg)
        return WireFrame(kind: .preview, payload: payload)
    }

    static func decode(_ payload: Data) throws -> (PreviewHeader, Data) {
        guard payload.count >= 2 else { throw FrameError.malformed }
        let bytes = [UInt8](payload.prefix(2))
        let n = Int(bytes[0]) << 8 | Int(bytes[1])
        guard payload.count >= 2 + n else { throw FrameError.malformed }
        let start = payload.startIndex
        let header = try WireCoding.decoder.decode(PreviewHeader.self, from: payload[(start + 2)..<(start + 2 + n)])
        return (header, Data(payload[(start + 2 + n)...]))
    }
}

enum ChunkCodec {
    static func encode(assetID: AssetID, offset: UInt64, data: Data) -> WireFrame {
        var payload = Data(capacity: data.count + 24)
        withUnsafeBytes(of: assetID.raw.uuid) { payload.append(contentsOf: $0) }
        for shift in stride(from: 56, through: 0, by: -8) { payload.append(UInt8((offset >> UInt64(shift)) & 0xff)) }
        payload.append(data)
        return WireFrame(kind: .chunk, payload: payload)
    }

    static func decode(_ payload: Data) throws -> (AssetID, UInt64, Data) {
        guard payload.count >= 24 else { throw FrameError.malformed }
        let bytes = [UInt8](payload.prefix(24))
        let uuid = UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                               bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
        var offset: UInt64 = 0
        for i in 16..<24 { offset = offset << 8 | UInt64(bytes[i]) }
        return (AssetID(uuid), offset, Data(payload.dropFirst(24)))
    }
}

enum WireCoding {
    static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .millisecondsSince1970
        e.nonConformingFloatEncodingStrategy = .throw
        return e
    }

    static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .millisecondsSince1970
        return d
    }
}

enum Base64URL {
    static func encode(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decode(_ string: String) -> Data? {
        var s = string.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s.append("=") }
        return Data(base64Encoded: s)
    }
}
