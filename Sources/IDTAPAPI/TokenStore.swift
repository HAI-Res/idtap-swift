// Where the `sid` session JWT lives between launches.
//
// The token IS the session (the server signs it; there is no refresh token), so it goes
// in the Keychain: service `studio.swara.idtap`, account = the base URL string, so a
// dev server and swara.studio can be signed in at once. Tests use `MemoryTokenStore`;
// nothing in the test suite touches the real keychain except the guarded keychain test.

import Foundation
import Security

public protocol TokenStore: AnyObject {
    func token(for account: String) -> String?
    func setToken(_ token: String?, for account: String)
}

public final class MemoryTokenStore: TokenStore {
    private var storage: [String: String] = [:]
    private let lock = NSLock()
    public init(_ initial: [String: String] = [:]) { storage = initial }
    public func token(for account: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return storage[account]
    }
    public func setToken(_ token: String?, for account: String) {
        lock.lock(); defer { lock.unlock() }
        if let token { storage[account] = token } else { storage.removeValue(forKey: account) }
    }
}

public final class KeychainTokenStore: TokenStore {
    public static let defaultService = "studio.swara.idtap"
    public let service: String
    /// What the keychain answered, per account. Every request reads the token, and a keychain
    /// read can block on an access prompt (a rebuilt binary is a new app to the keychain), so
    /// it is read once and then served from here.
    private var cache: [String: String?] = [:]
    private let lock = NSLock()
    public init(service: String = KeychainTokenStore.defaultService) { self.service = service }

    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    public func token(for account: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        if let cached = cache[account] { return cached }
        let read = readKeychain(account)
        cache[account] = .some(read)
        return read
    }

    private func readKeychain(_ account: String) -> String? {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func setToken(_ token: String?, for account: String) {
        lock.lock(); cache[account] = .some(token); lock.unlock()
        let q = query(account)
        guard let token else { SecItemDelete(q as CFDictionary); return }
        let data = Data(token.utf8)
        let update = [kSecValueData as String: data]
        let status = SecItemUpdate(q as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var add = q
            add[kSecValueData as String] = data
            // The token must be readable by a background refresh after first unlock, but
            // never leave this device in a backup.
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    /// True when this process can actually use the keychain (an unsigned test binary in CI
    /// often cannot: no keychain-access-group entitlement → errSecMissingEntitlement).
    public func isAvailable() -> Bool {
        let probe = "__availability_probe__"
        setToken("x", for: probe)
        let ok = token(for: probe) == "x"
        setToken(nil, for: probe)
        return ok
    }
}
