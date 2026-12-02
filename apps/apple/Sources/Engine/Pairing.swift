import Foundation
import os
import Security

/// Local setup only. No Sony sign-in, password, access token or refresh token is used.
enum Pairing {
    static let accountIDKey = "psnAccountID"
    static let onlineIDKey = "psnOnlineID"
    static let accountChanged = Notification.Name("Couchjet.Pairing.accountChanged")

    static var accountID: String? {
        get { UserDefaults.standard.string(forKey: accountIDKey) }
        set { UserDefaults.standard.set(newValue, forKey: accountIDKey) }
    }

    static var onlineID: String? {
        get { UserDefaults.standard.string(forKey: onlineIDKey) }
        set { UserDefaults.standard.set(newValue, forKey: onlineIDKey) }
    }

    /// Accept a decimal unsigned 64-bit PSN user ID, or its canonical eight-byte LE Base64 form.
    static func normalizedAccountID(_ input: String) -> String? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty, text.utf8.allSatisfy({ (48...57).contains($0) }), let number = UInt64(text), number != 0 {
            var le = number.littleEndian
            return withUnsafeBytes(of: &le) { Data($0).base64EncodedString() }
        }
        guard let data = Data(base64Encoded: text), data.count == 8,
              data.contains(where: { $0 != 0 }), data.base64EncodedString() == text
        else { return nil }
        return text
    }

    @MainActor
    static func setLocalAccount(_ input: String) -> Bool {
        guard let normalized = normalizedAccountID(input) else { return false }
        accountID = normalized
        onlineID = nil
        // A local account ID is not a PSN sign-in.
        return true
    }

    /// Forget the non-secret ID; console credentials are separately removed via Forget Pairing.
    /// No PSN access/refresh tokens are created by the hardened Apple application.
    @MainActor
    static func signOut() {
        accountID = nil
        onlineID = nil
        NotificationCenter.default.post(name: accountChanged, object: false)
    }

    static func pair(address: String, pin: String, expectedHostID: String) async throws {
        guard let accountID else { throw PairingProblem.notSignedIn }
        guard let expected = PairingCredentialStore.canonicalMAC(expectedHostID) else {
            throw PairingProblem.other
        }
        do {
            try await Task.detached {
                let result = try pairConsoleCredentials(host: address, pin: pin, accountId: accountID)
                guard PairingCredentialStore.canonicalMAC(result.mac) == expected else {
                    throw PairingProblem.other
                }
                try PairingCredentialStore.save(mac: expected, registKey: result.registKey, rpKey: result.rpKey)
            }.value
        } catch let error as PairingError {
            log.error("pairing failed: \(String(describing: error), privacy: .private)")
            throw PairingProblem(error)
        }
    }

    static let log = Logger(subsystem: "dev.couchjet.hardened.app", category: "pairing")
}

/// Fork-specific, device-local generic-password entries. No fallback to plaintext files.
/// The macOS login Keychain is used; iPad items are explicitly non-migrating.
enum PairingCredentialStore {
    private static let service = "dev.couchjet.hardened.pairing.v1"

    static func canonicalMAC(_ input: String?) -> String? {
        guard let input else { return nil }
        let bytes = input.utf8
        guard bytes.count == 12, bytes.allSatisfy({
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }) else { return nil }
        return input.lowercased()
    }

    private static func query(_ mac: String? = nil) -> [String: Any] {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service]
        if let mac { q[kSecAttrAccount as String] = mac }
        return q
    }

    static func save(mac: String, registKey: Data, rpKey: Data) throws {
        guard let mac = canonicalMAC(mac), registKey.count == 16, rpKey.count == 16 else {
            throw PairingProblem.other
        }
        let data = registKey + rpKey
        let q = query(mac)
        let update = [kSecValueData as String: data]
        var status = SecItemUpdate(q as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var item = q
            item[kSecValueData as String] = data
            #if os(iOS)
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            #endif
            status = SecItemAdd(item as CFDictionary, nil)
            if status == errSecDuplicateItem {
                status = SecItemUpdate(q as CFDictionary, update as CFDictionary)
            }
        }
        guard status == errSecSuccess else { throw StoreError(status: status) }
    }

    static func load(mac: String?) -> RegistKeys? {
        guard let mac = canonicalMAC(mac) else { return nil }
        var q = query(mac)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data, data.count == 32 else { return nil }
        return RegistKeys(registKey: Data(data.prefix(16)), rpKey: Data(data.suffix(16)))
    }

    static func remove(mac: String) throws {
        guard let mac = canonicalMAC(mac) else { return }
        let status = SecItemDelete(query(mac) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw StoreError(status: status) }
    }

    static func removeAll() throws {
        let status = SecItemDelete(query() as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw StoreError(status: status) }
    }

    struct StoreError: LocalizedError {
        let status: OSStatus
        var errorDescription: String? { "Could not access the pairing Keychain (OSStatus \(status)). No plaintext fallback is available." }
    }
}

enum PairingProblem: LocalizedError {
    case notSignedIn
    case unreachable
    case screenClosed
    case wrongCode
    case timedOut
    case signIn
    case other

    init(_ error: PairingError) {
        switch error {
        case .Unreachable: self = .unreachable
        case .PinScreenNotOpen: self = .screenClosed
        case .WrongPin: self = .wrongCode
        case .Timeout: self = .timedOut
        case .SignIn: self = .signIn
        case .Other: self = .other
        }
    }

    var errorDescription: String? {
        switch self {
        case .notSignedIn: "Enter your PlayStation account ID first."
        case .unreachable: "Your PlayStation didn’t answer. Make sure it’s on and on the same network as this \(ThisDevice.name)."
        case .screenClosed: "The code screen on your PlayStation closed. Open it again and type the new code."
        case .wrongCode: "That code didn’t match. Check the TV and try again."
        case .timedOut: "Your PlayStation stopped answering partway through. Try again."
        // The detail behind these two is technical (HTTP, sockets); the person can only retry.
        case .signIn: "Signing in to PlayStation Network didn’t work. Try again."
        case .other: "Setup didn’t finish. Try again with a new code. If it keeps failing, restart your PlayStation."
        }
    }
}
