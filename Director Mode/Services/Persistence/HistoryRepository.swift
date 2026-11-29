import Foundation
import SwiftData

enum DirectorSchemaV1: VersionedSchema {
    static let versionIdentifier = Schema.Version(1, 0, 0)
    static var models: [any PersistentModel.Type] { [SessionRecordModel.self, PeerRecordModel.self] }

    @Model
    final class SessionRecordModel {
        @Attribute(.unique) var sessionID: UUID
        var partnerPeerID: UUID
        var partnerName: String
        var localRole: String
        var startedAt: Date
        var endedAt: Date?
        var lifecycle: String
        var keptCount: Int
        var capturedCount: Int
        var lastSequence: Int
        var localPendingEnd: Bool
        /// Replicated session snapshot (metadata only; media bytes live in MediaVault files).
        var stateData: Data
        var exportsData: Data?

        init(sessionID: UUID, partnerPeerID: UUID, partnerName: String, localRole: String, startedAt: Date,
             lifecycle: String, stateData: Data) {
            self.sessionID = sessionID
            self.partnerPeerID = partnerPeerID
            self.partnerName = partnerName
            self.localRole = localRole
            self.startedAt = startedAt
            self.lifecycle = lifecycle
            self.keptCount = 0
            self.capturedCount = 0
            self.lastSequence = 0
            self.localPendingEnd = false
            self.stateData = stateData
        }
    }

    @Model
    final class PeerRecordModel {
        @Attribute(.unique) var peerID: UUID
        var name: String
        var lastSessionAt: Date
        var lastKeptCount: Int
        var pairingConsented: Bool

        init(peerID: UUID, name: String, lastSessionAt: Date, lastKeptCount: Int) {
            self.peerID = peerID
            self.name = name
            self.lastSessionAt = lastSessionAt
            self.lastKeptCount = lastKeptCount
            self.pairingConsented = true
        }
    }
}

typealias SessionRecordModel = DirectorSchemaV1.SessionRecordModel
typealias PeerRecordModel = DirectorSchemaV1.PeerRecordModel

enum DirectorMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] { [DirectorSchemaV1.self] }
    static var stages: [MigrationStage] { [] }
}

struct SessionSummary: Sendable, Identifiable, Hashable {
    var id: SessionID
    var partnerPeerID: PeerID
    var partnerName: String
    var localRole: SessionRole
    var startedAt: Date
    var endedAt: Date?
    var lifecycle: SessionLifecycle
    var keptCount: Int
    var capturedCount: Int
    var localPendingEnd: Bool
    var firstKeptReview: MediaDescriptor?
}

struct PeerSummary: Sendable, Identifiable, Equatable {
    var id: PeerID
    var name: String
    var lastSessionAt: Date
    var lastKeptCount: Int
}

/// SwiftData journal owned by one ModelActor; only immutable values leave it (§9.2).
@ModelActor
actor HistoryRepository {
    static func makeContainer(inMemory: Bool = false) throws -> ModelContainer {
        let schema = Schema(versionedSchema: DirectorSchemaV1.self)
        let configuration: ModelConfiguration
        if inMemory {
            configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        } else {
            let dir = try StoragePaths.journalDirectory()
            configuration = ModelConfiguration(schema: schema, url: dir.appending(path: "Director.store"))
        }
        return try ModelContainer(for: schema, migrationPlan: DirectorMigrationPlan.self, configurations: configuration)
    }

    func save(state: SessionState, localPeer: PeerID, pendingEnd: Bool) throws {
        let id = state.sessionID.raw
        let data = try WireCoding.encoder.encode(state)
        let partner = state.partner(of: localPeer)
        let localRole = state.role(of: localPeer) ?? .subject
        let record: SessionRecordModel
        if let existing = try modelContext.fetch(FetchDescriptor<SessionRecordModel>(predicate: #Predicate { $0.sessionID == id })).first {
            record = existing
            // Never go backwards; at the same sequence only a newly recorded local end is written.
            let seq = Int(state.sequence)
            if seq < existing.lastSequence { return }
            if seq == existing.lastSequence, !(pendingEnd && !existing.localPendingEnd) { return }
        } else {
            record = SessionRecordModel(sessionID: id, partnerPeerID: partner.peerID.raw, partnerName: partner.name,
                                        localRole: localRole.rawValue, startedAt: state.startedAt,
                                        lifecycle: state.lifecycle.rawValue, stateData: data)
            modelContext.insert(record)
        }
        record.partnerName = partner.name
        record.stateData = data
        record.lifecycle = state.lifecycle.rawValue
        record.endedAt = state.closure?.endedAt
        record.keptCount = state.keptShots.count
        record.capturedCount = state.capturedCount
        record.lastSequence = Int(state.sequence)
        // A local end is sticky until the session is reconciled as ended.
        record.localPendingEnd = (pendingEnd || record.localPendingEnd) && state.lifecycle != .ended
        try modelContext.save()
    }

    func saveExports(_ batches: [ExportBatch], session: SessionID) throws {
        let id = session.raw
        guard let record = try modelContext.fetch(FetchDescriptor<SessionRecordModel>(predicate: #Predicate { $0.sessionID == id })).first else { return }
        record.exportsData = try WireCoding.encoder.encode(batches)
        try modelContext.save()
    }

    func exports(session: SessionID) -> [ExportBatch] {
        let id = session.raw
        guard let record = try? modelContext.fetch(FetchDescriptor<SessionRecordModel>(predicate: #Predicate { $0.sessionID == id })).first,
              let data = record.exportsData else { return [] }
        return (try? WireCoding.decoder.decode([ExportBatch].self, from: data)) ?? []
    }

    func state(for session: SessionID) -> SessionState? {
        let id = session.raw
        guard let record = try? modelContext.fetch(FetchDescriptor<SessionRecordModel>(predicate: #Predicate { $0.sessionID == id })).first else { return nil }
        return try? WireCoding.decoder.decode(SessionState.self, from: record.stateData)
    }

    func sessions() -> [SessionSummary] {
        let descriptor = FetchDescriptor<SessionRecordModel>(sortBy: [SortDescriptor(\.startedAt, order: .reverse)])
        let records = (try? modelContext.fetch(descriptor)) ?? []
        return records.map { r in
            let state = try? WireCoding.decoder.decode(SessionState.self, from: r.stateData)
            return SessionSummary(
                id: SessionID(r.sessionID), partnerPeerID: PeerID(r.partnerPeerID), partnerName: r.partnerName,
                localRole: SessionRole(rawValue: r.localRole) ?? .subject, startedAt: r.startedAt, endedAt: r.endedAt,
                lifecycle: SessionLifecycle(rawValue: r.lifecycle) ?? .active, keptCount: r.keptCount,
                capturedCount: r.capturedCount, localPendingEnd: r.localPendingEnd,
                firstKeptReview: state?.keptShots.first?.review
            )
        }
    }

    /// Sessions that were active when the app last stopped (crash/relaunch recovery).
    func unfinishedSessions() -> [SessionSummary] {
        sessions().filter { $0.lifecycle == .active }
    }

    func recordPeer(_ peer: PeerID, name: String, at date: Date, kept: Int) throws {
        let id = peer.raw
        if let existing = try modelContext.fetch(FetchDescriptor<PeerRecordModel>(predicate: #Predicate { $0.peerID == id })).first {
            existing.name = name
            existing.lastSessionAt = max(existing.lastSessionAt, date)
            existing.lastKeptCount = kept
        } else {
            modelContext.insert(PeerRecordModel(peerID: id, name: name, lastSessionAt: date, lastKeptCount: kept))
        }
        try modelContext.save()
    }

    func peers() -> [PeerSummary] {
        let descriptor = FetchDescriptor<PeerRecordModel>(sortBy: [SortDescriptor(\.lastSessionAt, order: .reverse)])
        return ((try? modelContext.fetch(descriptor)) ?? []).map {
            PeerSummary(id: PeerID($0.peerID), name: $0.name, lastSessionAt: $0.lastSessionAt, lastKeptCount: $0.lastKeptCount)
        }
    }

    func updatePeerName(_ peer: PeerID, name: String) throws {
        let id = peer.raw
        if let existing = try modelContext.fetch(FetchDescriptor<PeerRecordModel>(predicate: #Predicate { $0.peerID == id })).first {
            existing.name = name
            try modelContext.save()
        }
    }

    /// Sessions that are over on this phone (ended, or ended locally), for startup cleanup.
    func finishedStates() -> [SessionState] {
        let records = (try? modelContext.fetch(FetchDescriptor<SessionRecordModel>())) ?? []
        return records.filter { $0.lifecycle == SessionLifecycle.ended.rawValue || $0.localPendingEnd }
            .compactMap { try? WireCoding.decoder.decode(SessionState.self, from: $0.stateData) }
    }

    func markAbandonedAsPendingEnd() throws {
        let active = SessionLifecycle.active.rawValue
        let records = try modelContext.fetch(FetchDescriptor<SessionRecordModel>(predicate: #Predicate { $0.lifecycle == active }))
        for r in records { r.localPendingEnd = true }
        try modelContext.save()
    }
}
