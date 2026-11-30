import Foundation
import Testing
@testable import DirectorDomain

@Suite("Wire protocol and invitations §11")
struct ProtocolTests {
    @Test("Control frames round trip across arbitrary read boundaries")
    func framing() throws {
        let env = ControlEnvelope(connectionEpoch: 3, message: .ping(sent: 1.5))
        let data = try FrameCodec.encodeControl(env) + FrameCodec.encodeControl(ControlEnvelope(connectionEpoch: 3, message: .leave))
        var decoder = FrameDecoder()
        var frames: [WireFrame] = []
        for byte in data { frames += try decoder.append(Data([byte])) }
        #expect(frames.count == 2)
        #expect(try FrameCodec.decodeControl(frames[0].payload).message == .ping(sent: 1.5))
        #expect(try FrameCodec.decodeControl(frames[1].payload).message == .leave)
    }

    @Test("Oversized and unknown frames are rejected before allocation (ACC-50)")
    func limits() {
        var decoder = FrameDecoder()
        let huge: [UInt8] = [0x10, 0x00, 0x00, 0x00, 1]
        #expect(throws: FrameError.self) { try decoder.append(Data(huge)) }
        var d2 = FrameDecoder()
        #expect(throws: FrameError.unknownKind(9)) { try d2.append(Data([0, 0, 0, 2, 9, 0])) }
        var d3 = FrameDecoder()
        d3.handshakeOnly = true
        #expect(throws: FrameError.self) { try d3.append(Data([0, 0, 0x20, 0, 1])) }
        var d4 = FrameDecoder()
        d4.handshakeOnly = true
        #expect(throws: FrameError.self) { try d4.append(Data([0, 0, 0, 2, 2, 0])) }
    }

    @Test("Preview and chunk payloads round trip")
    func binaryPayloads() throws {
        let header = PreviewHeader(mediaEpoch: 2, frameID: 99, captureTime: 12.25, width: 540, height: 720)
        let frame = try PreviewCodec.encode(header: header, jpeg: Data([1, 2, 3]))
        let (h, jpeg) = try PreviewCodec.decode(frame.payload)
        #expect(h == header && jpeg == Data([1, 2, 3]))
        let id = AssetID()
        let chunk = ChunkCodec.encode(assetID: id, offset: 0x0102_0304_0506, data: Data([9, 8]))
        let (cid, off, bytes) = try ChunkCodec.decode(chunk.payload)
        #expect(cid == id && off == 0x0102_0304_0506 && bytes == Data([9, 8]))
    }

    @Test("Reconnect messages round trip (resume port, transfer progress)")
    func reconnectMessages() throws {
        let progress = [TransferProgress(assetID: AssetID(), received: 196_608)]
        for message in [ControlMessage.resumeHint(port: 52_011), .transferProgress(progress)] {
            let decoded = try FrameCodec.decodeControl(try FrameCodec.encodeControl(ControlEnvelope(connectionEpoch: 2, message: message)).dropFirst(5))
            #expect(decoded.message == message)
        }
    }

    @Test("Session messages encode with strong IDs and survive JSON")
    func sessionMessages() throws {
        let state = DemoScenario.completedJourney()
        let env = ControlEnvelope(connectionEpoch: 1, message: .snapshot(state))
        let decoded = try FrameCodec.decodeControl(try FrameCodec.encodeControl(env).dropFirst(5))
        #expect(decoded.message == .snapshot(state))
    }

    private func invitation(expires: Date, host: PeerID = PeerID()) -> Invitation {
        Invitation(v: 1, sessionID: SessionID(), serviceName: "director-abc123", hostPeerID: host,
                   token: Base64URL.encode(Data(repeating: 7, count: 32)), expiresAt: expires, starterRole: .subject)
    }

    @Test("Invitation round trip and joiner role (ACC-02)")
    func invitationRoundTrip() throws {
        let now = Date()
        let inv = invitation(expires: now.addingTimeInterval(120))
        let parsed = try Invitation.parse(inv.urlString, localPeerID: PeerID(), now: now).get()
        #expect(parsed.sessionID == inv.sessionID && parsed.joinerRole == .photographer)
        #expect(abs(parsed.expiresAt.timeIntervalSince(inv.expiresAt)) < 1)
    }

    @Test("Expired, self, foreign and malformed codes have distinct errors (ACC-04)")
    func invitationErrors() {
        let now = Date()
        let me = PeerID()
        #expect(Invitation.parse(invitation(expires: now.addingTimeInterval(-301)).urlString, localPeerID: me, now: now) == .failure(.expired))
        // A joiner clock a few minutes ahead still reaches the host, which decides (SEC-13).
        #expect((try? Invitation.parse(invitation(expires: now.addingTimeInterval(-60)).urlString, localPeerID: me, now: now).get()) != nil)
        #expect(Invitation.parse(invitation(expires: now.addingTimeInterval(60), host: me).urlString, localPeerID: me, now: now) == .failure(.selfInvite))
        #expect(Invitation.parse("https://example.com", localPeerID: me, now: now) == .failure(.notDirector))
        #expect(Invitation.parse(Invitation.scheme + "!!!", localPeerID: me, now: now) == .failure(.malformed))
        let v2 = Invitation.scheme + Base64URL.encode(Data(#"{"v":2}"#.utf8))
        #expect(Invitation.parse(v2, localPeerID: me, now: now) == .failure(.unsupportedVersion))
        let big = Invitation.scheme + Base64URL.encode(Data(repeating: 65, count: 4000))
        #expect(Invitation.parse(big, localPeerID: me, now: now) == .failure(.tooLarge))
    }
}

@Suite("Export receipts §15")
struct ExportTests {
    let local = PeerID()
    let remote = PeerID()

    func batch(destinations: [PeerID]) -> ExportBatch {
        let items = (0..<3).map { _ in ExportItem(shotID: ShotID(), assetID: AssetID(), sha256: UUID().uuidString) }
        return ExportBatch(request: ExportRequest(batchID: BatchID(), sessionID: SessionID(), items: items,
                                                  destinations: destinations, initiator: local, createdAt: Date()))
    }

    @Test("Both-phone success requires every receipt on both devices (ACC-39)")
    func bothPhones() {
        var b = batch(destinations: [local, remote])
        b.setAll(.saved, device: local)
        #expect(b.summary(local: local, partner: remote, partnerName: "Tom").text == "Saved here · waiting for Tom")
        b.setAll(.saved, device: remote)
        #expect(b.summary(local: local, partner: remote, partnerName: "Tom").text == "Saved to both phones")
    }

    @Test("Partial, declined and remote-only outcomes are named truthfully (ACC-40, ACC-57)")
    func partial() {
        var b = batch(destinations: [local, remote])
        b.setAll(.saved, device: local)
        b.setAll(.declined, device: remote)
        #expect(b.summary(local: local, partner: remote, partnerName: "Tom").text == "Saved here · Tom hasn't saved yet")
        var c = batch(destinations: [local, remote])
        c.setAll(.failed, device: local)
        c.setAll(.saved, device: remote)
        #expect(c.summary(local: local, partner: remote, partnerName: "Tom").text == "Saved on Tom's phone · couldn't save here")
        var d = batch(destinations: [local])
        d.setAll(.uncertain, device: local)
        #expect(d.summary(local: local, partner: nil, partnerName: "Tom").needsAction)
    }

    @Test("Recorded success is never downgraded; retries target only unresolved assets (ACC-41)")
    func retries() {
        var b = batch(destinations: [local])
        let first = b.request.items[0]
        b.set(.saved, device: local, asset: first.assetID)
        b.set(.failed, device: local, asset: first.assetID)
        #expect(b.states[local]?[first.assetID] == .saved)
        #expect(b.unresolvedAssets(for: local).count == 2)
        // A receipt with a mismatched hash is ignored.
        b.apply(ExportReceipt(batchID: b.request.batchID, device: local, assetID: b.request.items[1].assetID, sha256: "wrong", state: .saved, completedAt: Date()))
        #expect(b.unresolvedAssets(for: local).count == 2)
    }
}
