import CryptoKit
import Foundation
import ImageIO
import UIKit

enum StoragePaths {
    static func applicationSupport() throws -> URL {
        let url = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appending(path: "Director", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Session journal and media are device-local and excluded from backup (§10.4).
    static func excluded(_ name: String) throws -> URL {
        var url = try applicationSupport().appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
        return url
    }

    static func journalDirectory() throws -> URL { try excluded("Journal") }
    static func mediaDirectory() throws -> URL { try excluded("Media") }
}

enum VaultError: Error, Equatable {
    case tooLarge
    case outOfOrder
    case hashMismatch
    case sizeMismatch
    case unknownAsset
    case diskFull
}

/// Owns photo files: atomic commits, hashing, retention and thumbnails (§10.4).
actor MediaVault {
    private let root: URL
    private var incoming: [AssetID: Incoming] = [:]
    private var thumbnailCache = NSCache<NSString, UIImage>()

    private struct Incoming {
        var descriptor: MediaDescriptor
        var session: SessionID
        var tempURL: URL
        var handle: FileHandle
        var received: Int
        var hasher: SHA256
        var order: Int
    }
    private var incomingCounter = 0
    static let maxConcurrentIncoming = 2
    static let maxPixelSide = 20_000

    init(subdirectory: String = "Media") {
        root = (try? StoragePaths.excluded(subdirectory)) ?? FileManager.default.temporaryDirectory.appending(path: "Director\(subdirectory)")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        thumbnailCache.totalCostLimit = 48 * 1024 * 1024
    }

    static func fileExtension(for uti: String) -> String {
        switch uti {
        case "public.heic": "heic"
        case "public.png": "png"
        default: "jpg"
        }
    }

    private func directory(for session: SessionID) throws -> URL {
        let dir = root.appending(path: session.description, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func finalURL(_ descriptor: MediaDescriptor, session: SessionID) -> URL {
        root.appending(path: session.description).appending(path: "\(descriptor.assetID).\(Self.fileExtension(for: descriptor.uti))")
    }

    func exists(_ descriptor: MediaDescriptor, session: SessionID) -> Bool {
        FileManager.default.fileExists(atPath: finalURL(descriptor, session: session).path)
    }

    /// Write locally produced bytes atomically and return a descriptor with its verified hash.
    func store(_ data: Data, asset: AssetID, kind: MediaKind, uti: String, width: Int, height: Int, session: SessionID) throws -> MediaDescriptor {
        let descriptor = MediaDescriptor(assetID: asset, kind: kind, byteCount: data.count, sha256: Secrets.sha256Hex(data),
                                         uti: uti, pixelWidth: width, pixelHeight: height)
        let dir = try directory(for: session)
        let temp = dir.appending(path: ".tmp-\(UUID().uuidString)")
        do {
            try data.write(to: temp, options: [.completeFileProtectionUntilFirstUserAuthentication])
            let handle = try FileHandle(forUpdating: temp)
            try handle.synchronize()
            try handle.close()
            let final = finalURL(descriptor, session: session)
            if FileManager.default.fileExists(atPath: final.path) {
                _ = try FileManager.default.replaceItemAt(final, withItemAt: temp)
            } else {
                try FileManager.default.moveItem(at: temp, to: final)
            }
        } catch {
            try? FileManager.default.removeItem(at: temp)
            if (error as NSError).code == NSFileWriteOutOfSpaceError { throw VaultError.diskFull }
            throw error
        }
        return descriptor
    }

    // MARK: Incoming transfers

    /// Returns false when the asset is already committed here (nothing to receive).
    @discardableResult
    func beginIncoming(_ descriptor: MediaDescriptor, session: SessionID) throws -> Bool {
        if exists(descriptor, session: session) { return false }
        let limit = descriptor.kind == .original ? WireProtocol.maxOriginalBytes : WireProtocol.maxReviewBytes
        // Each side is bounded first so the product can't overflow.
        guard descriptor.byteCount > 0, descriptor.byteCount <= limit,
              (1...Self.maxPixelSide).contains(descriptor.pixelWidth), (1...Self.maxPixelSide).contains(descriptor.pixelHeight),
              descriptor.pixelWidth * descriptor.pixelHeight <= 80_000_000 else { throw VaultError.tooLarge }
        // A resend after a reconnect continues the partial file instead of starting over.
        if let existing = incoming[descriptor.assetID], existing.descriptor == descriptor { return true }
        if let existing = incoming.removeValue(forKey: descriptor.assetID) {
            try? existing.handle.close()
            try? FileManager.default.removeItem(at: existing.tempURL)
        }
        // At most two transfers in flight; the oldest stalled one gives way.
        while incoming.count >= Self.maxConcurrentIncoming, let oldest = incoming.min(by: { $0.value.order < $1.value.order })?.key {
            cancelIncoming(oldest)
        }
        let dir = try directory(for: session)
        let temp = dir.appending(path: ".in-\(descriptor.assetID)")
        FileManager.default.createFile(atPath: temp.path, contents: nil,
                                       attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        let handle = try FileHandle(forWritingTo: temp)
        incomingCounter += 1
        incoming[descriptor.assetID] = Incoming(descriptor: descriptor, session: session, tempURL: temp, handle: handle, received: 0,
                                                hasher: SHA256(), order: incomingCounter)
        return true
    }

    /// Append a chunk; returns the committed URL when the asset is complete and verified.
    func appendIncoming(_ asset: AssetID, offset: UInt64, data: Data) throws -> (MediaDescriptor, URL)? {
        guard var entry = incoming[asset] else { throw VaultError.unknownAsset }
        // The sender restarted from the beginning: discard what we had.
        if offset == 0, entry.received > 0 {
            try entry.handle.truncate(atOffset: 0)
            entry.received = 0
            entry.hasher = SHA256()
        }
        guard offset == UInt64(entry.received) else { throw VaultError.outOfOrder }
        guard entry.received + data.count <= entry.descriptor.byteCount else { throw VaultError.sizeMismatch }
        try entry.handle.write(contentsOf: data)
        entry.hasher.update(data: data)
        entry.received += data.count
        incoming[asset] = entry
        guard entry.received == entry.descriptor.byteCount else { return nil }

        incoming.removeValue(forKey: asset)
        try entry.handle.synchronize()
        try entry.handle.close()
        let digest = entry.hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard digest == entry.descriptor.sha256 else {
            try? FileManager.default.removeItem(at: entry.tempURL)
            throw VaultError.hashMismatch
        }
        let final = finalURL(entry.descriptor, session: entry.session)
        // A committed asset is never replaced; a verified duplicate just confirms it again.
        if FileManager.default.fileExists(atPath: final.path) {
            try? FileManager.default.removeItem(at: entry.tempURL)
            return (entry.descriptor, final)
        }
        try FileManager.default.moveItem(at: entry.tempURL, to: final)
        return (entry.descriptor, final)
    }

    /// Bytes received so far for each unfinished transfer.
    func incomingProgress() -> [TransferProgress] {
        incoming.map { TransferProgress(assetID: $0.key, received: UInt64($0.value.received)) }.filter { $0.received > 0 }
    }

    func cancelIncoming(_ asset: AssetID) {
        guard let entry = incoming.removeValue(forKey: asset) else { return }
        try? entry.handle.close()
        try? FileManager.default.removeItem(at: entry.tempURL)
    }

    // MARK: Reading

    func data(_ descriptor: MediaDescriptor, session: SessionID) -> Data? {
        try? Data(contentsOf: finalURL(descriptor, session: session))
    }

    /// Downsampled image via ImageIO; never decodes full originals for lists.
    func image(_ descriptor: MediaDescriptor, session: SessionID, maxPixel: Int) -> UIImage? {
        let key = "\(descriptor.assetID)-\(maxPixel)" as NSString
        if let cached = thumbnailCache.object(forKey: key) { return cached }
        let url = finalURL(descriptor, session: session)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let image = UIImage(cgImage: cg)
        thumbnailCache.setObject(image, forKey: key, cost: cg.bytesPerRow * cg.height)
        return image
    }

    // MARK: Retention

    /// Purge every file in a session except the listed assets (deleted/unreviewed pixels, §10.4).
    func purge(session: SessionID, keeping keep: Set<AssetID>) {
        let dir = root.appending(path: session.description)
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
        for file in files {
            // In-progress downloads/writes (".in-", ".tmp-") are finished or cleaned by their owners.
            if file.lastPathComponent.hasPrefix(".") { continue }
            let stem = file.deletingPathExtension().lastPathComponent
            if let id = AssetID(string: stem), keep.contains(id) { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    func deleteAsset(_ descriptor: MediaDescriptor, session: SessionID) {
        try? FileManager.default.removeItem(at: finalURL(descriptor, session: session))
    }

    /// Demo builds only: start each launch with an empty media folder.
    func removeAllSessions() {
        guard let sessions = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return }
        sessions.forEach { try? FileManager.default.removeItem(at: $0) }
    }

    /// Startup reconciliation: remove partial temporary files from interrupted transactions and share copies
    /// left behind if the app stopped while a share sheet was open.
    func cleanupTemporaryFiles() {
        let tmp = FileManager.default.temporaryDirectory
        for url in (try? FileManager.default.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil)) ?? []
        where url.lastPathComponent.hasPrefix("share-") {
            try? FileManager.default.removeItem(at: url)
        }
        guard let sessions = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return }
        for dir in sessions {
            guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { continue }
            for file in files where file.lastPathComponent.hasPrefix(".tmp-") || file.lastPathComponent.hasPrefix(".in-") {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    /// Copy files to a share-only temporary folder that the caller removes after the share completes.
    func shareCopies(_ items: [(MediaDescriptor, SessionID, String)]) throws -> [URL] {
        let dir = FileManager.default.temporaryDirectory.appending(path: "share-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return try items.map { descriptor, session, name in
            let target = dir.appending(path: "\(name).\(Self.fileExtension(for: descriptor.uti))")
            try FileManager.default.copyItem(at: finalURL(descriptor, session: session), to: target)
            return target
        }
    }
}
