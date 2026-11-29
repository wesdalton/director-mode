import Foundation

/// QR invitation payload (§11.2), adapted for the TLS-PSK transport recorded in ADR-0002.
struct Invitation: Codable, Sendable, Equatable {
    var v: Int
    var sessionID: SessionID
    /// Opaque Bonjour instance name; rotates with each invitation.
    var serviceName: String
    var hostPeerID: PeerID
    /// 32 random bytes, base64url. Single-use bearer secret and TLS pre-shared key.
    var token: String
    var expiresAt: Date
    var starterRole: SessionRole

    static let version = 1
    static let lifetime: Double = 120
    static let scheme = "director://pair?payload="
    static let maxDecodedBytes = 2048
    /// The joiner's clock may be ahead of the host's; the host's monotonic timer is authoritative.
    static let clockSkewTolerance: Double = 300

    var urlString: String {
        let data = (try? Self.encoder.encode(self)) ?? Data()
        return Self.scheme + Base64URL.encode(data)
    }

    var tokenBytes: Data? { Base64URL.decode(token) }

    private static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = .sortedKeys
        return e
    }

    private static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    enum ParseError: Error, Equatable {
        case notDirector
        case tooLarge
        case malformed
        case unsupportedVersion
        case expired
        case selfInvite
    }

    var joinerRole: SessionRole { starterRole.complement }

    /// Parse only the Director schema. Arbitrary URLs are never opened.
    static func parse(_ string: String, localPeerID: PeerID, now: Date) -> Result<Invitation, ParseError> {
        guard string.hasPrefix(scheme) else { return .failure(.notDirector) }
        let encoded = String(string.dropFirst(scheme.count))
        guard encoded.count <= maxDecodedBytes * 4 / 3 + 4 else { return .failure(.tooLarge) }
        guard let data = Base64URL.decode(encoded) else { return .failure(.malformed) }
        guard data.count <= maxDecodedBytes else { return .failure(.tooLarge) }
        if let probe = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let version = probe["v"] as? Int, version != Self.version {
            return .failure(.unsupportedVersion)
        }
        guard let invitation = try? decoder.decode(Invitation.self, from: data) else { return .failure(.malformed) }
        guard invitation.v == version else { return .failure(.unsupportedVersion) }
        guard let token = invitation.tokenBytes, token.count == 32 else { return .failure(.malformed) }
        guard !invitation.serviceName.isEmpty, invitation.serviceName.count <= 63 else { return .failure(.malformed) }
        guard invitation.hostPeerID != localPeerID else { return .failure(.selfInvite) }
        guard invitation.expiresAt.addingTimeInterval(clockSkewTolerance) > now else { return .failure(.expired) }
        return .success(invitation)
    }

    static func userMessage(for error: ParseError) -> String {
        switch error {
        case .notDirector, .malformed, .tooLarge: "That isn't a Director code."
        case .unsupportedVersion: "Update Director on both phones."
        case .expired: "That code expired. Ask your partner to show the new one."
        case .selfInvite: "That's this phone's own code."
        }
    }
}
