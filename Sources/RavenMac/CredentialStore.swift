import Foundation
import RavenKit
import Security

/// The login in the user's file-based Keychain. The data protection Keychain needs a real signing identity.
/// Calls run one after another in the order they are made, so an old delete cannot remove a new login.
nonisolated enum CredentialStore {
    struct AccessDenied: Error {}

    /// By bundle id, so the dev app has a login of its own and the two can run side by side.
    private static var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: Bundle.main.bundleIdentifier ?? "github.harshtandiya.frappe-raven", kSecAttrAccount: "login"]
    }

    /// Returns nil when there is no saved login. Can wait for a long time: after a rebuild macOS asks the user.
    nonisolated(nonsending) static func load() async throws -> Credentials? {
        try await offMain {
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query.merging([kSecReturnData: true]) { $1 } as CFDictionary, &result)
            if status == errSecItemNotFound { return nil }
            guard status == errSecSuccess, let data = result as? Data else { throw AccessDenied() }
            return try? JSONDecoder().decode(Credentials.self, from: data)
        }
    }

    nonisolated(nonsending) static func save(_ credentials: Credentials) async throws {
        let data = try JSONEncoder().encode(credentials)
        try await offMain {
            // Not an update: an item of an earlier build refuses that when the user denied access to it.
            SecItemDelete(query as CFDictionary)
            let status = SecItemAdd(query.merging([kSecValueData: data, kSecAttrLabel: Bundle.main.object(forInfoDictionaryKey: "CFBundleName") ?? "Raven"]) { $1 } as CFDictionary, nil)
            guard status == errSecSuccess else { throw AccessDenied() }
        }
    }

    nonisolated(nonsending) static func delete() async throws {
        try await offMain {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw AccessDenied() }
        }
    }

    private static let queue = DispatchQueue(label: "local.raven-mac.keychain", qos: .userInitiated)

    /// Security calls block on a system dialog, so they get a real thread and not one of Swift's few.
    private nonisolated(nonsending) static func offMain<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result { try work() }) }
        }
    }
}
