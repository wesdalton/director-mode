import CryptoKit
import Foundation
import Security

/// App-scoped Keychain items, WhenUnlockedThisDeviceOnly, never synced or shared.
enum Keychain {
    static let service = "director.secrets"

    static func data(account: String) -> Data? { read(account: account).data }

    /// Data plus the raw status, so "not found" can be told apart from a temporary Keychain error.
    static func read(account: String) -> (data: Data?, status: OSStatus) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return (status == errSecSuccess ? result as? Data : nil, status)
    }

    @discardableResult
    static func set(_ data: Data, account: String) -> Bool {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let update: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        let status = SecItemUpdate(base as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var add = base
            add.merge(update) { $1 }
            return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
        }
        return status == errSecSuccess
    }

    static func delete(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

enum Secrets {
    static func random(_ count: Int = 32) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        precondition(status == errSecSuccess, "Secure random generation failed")
        return Data(bytes)
    }

    static func constantTimeEqual(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for (x, y) in zip(a, b) { diff |= x ^ y }
        return diff == 0
    }

    static func hmac(_ message: Data, key: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: key)))
    }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// Stable device-local peer identity plus remembered-partner pair secrets.
enum LocalIdentity {
    static let peerID: PeerID = {
        let (data, status) = Keychain.read(account: "local-peer-id")
        if let data, let text = String(data: data, encoding: .utf8), let id = PeerID(string: text) {
            return id
        }
        let id = PeerID()
        // Only a genuinely missing identity is replaced; on any other Keychain error this launch uses a
        // temporary ID and the stored one survives for next time.
        if status == errSecItemNotFound { Keychain.set(Data(id.description.utf8), account: "local-peer-id") }
        return id
    }()

    static func pairSecret(for peer: PeerID) -> Data? { Keychain.data(account: "pair-\(peer)") }
    static func setPairSecret(_ secret: Data, for peer: PeerID) { Keychain.set(secret, account: "pair-\(peer)") }
    static func forgetPair(_ peer: PeerID) { Keychain.delete(account: "pair-\(peer)") }
}
