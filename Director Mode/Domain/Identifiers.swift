import Foundation

/// Strongly typed UUID wrapper so session, shot, peer and asset identifiers cannot be mixed.
struct Identifier<Tag>: Hashable, Codable, Sendable, CustomStringConvertible, Comparable {
    let raw: UUID

    init() { raw = UUID() }
    init(_ raw: UUID) { self.raw = raw }
    init?(string: String) {
        guard let uuid = UUID(uuidString: string) else { return nil }
        raw = uuid
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)
        guard let uuid = UUID(uuidString: text) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid UUID")
        }
        raw = uuid
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(raw.uuidString.lowercased())
    }

    var description: String { raw.uuidString.lowercased() }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.raw.uuidString < rhs.raw.uuidString }
}

enum SessionTag {}
enum ShotTag {}
enum PeerTag {}
enum InstructionTag {}
enum OperationTag {}
enum AssetTag {}
enum BatchTag {}
enum CameraConfigurationTag {}

typealias SessionID = Identifier<SessionTag>
typealias ShotID = Identifier<ShotTag>
typealias PeerID = Identifier<PeerTag>
typealias InstructionID = Identifier<InstructionTag>
typealias OperationID = Identifier<OperationTag>
typealias AssetID = Identifier<AssetTag>
typealias BatchID = Identifier<BatchTag>
typealias CameraConfigurationID = Identifier<CameraConfigurationTag>
