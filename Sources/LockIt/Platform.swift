import Foundation
import ScreenTimeExchange
import Security

enum AppIssue: LocalizedError {
    case keychain(OSStatus), oversized, missing, developerModeDisabled

    var errorDescription: String? {
        switch self {
        case .keychain(let status): "Keychain is unavailable (\(status)). Unlock it and try again."
        case .oversized: "This attachment is too large for a Screen Time setup."
        case .missing: "That setup is no longer available."
        case .developerModeDisabled: "Enable Developer Mode in the LockIt menu to test locally."
        }
    }
}

enum Vault {
    /// The pre-rename bundle ID, kept so existing held PINs stay readable. Don’t change it.
    private static let service = "com.local.lockit"

    private static func query(_ name: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: name
        ]
    }

    static func put(_ data: Data, as name: String) throws {
        let match = query(name)
        let values = [kSecValueData as String: data]
        let result = SecItemUpdate(match as CFDictionary, values as CFDictionary)
        if result == errSecItemNotFound {
            let item = match.merging(values) { _, new in new }
            let status = SecItemAdd(item as CFDictionary, nil)
            guard status == errSecSuccess else { throw AppIssue.keychain(status) }
        } else if result != errSecSuccess {
            throw AppIssue.keychain(result)
        }
    }

    static func get(_ name: String) throws -> Data {
        var match = query(name)
        match[kSecReturnData as String] = true
        match[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let result = SecItemCopyMatching(match as CFDictionary, &item)
        guard result != errSecItemNotFound else { throw ExchangeError.missingKey }
        guard result == errSecSuccess, let data = item as? Data else { throw AppIssue.keychain(result) }
        return data
    }

    static func creationDate(_ name: String) -> Date? {
        var match = query(name)
        match[kSecReturnAttributes as String] = true
        match[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(match as CFDictionary, &item) == errSecSuccess,
              let attributes = item as? [String: Any] else { return nil }
        return attributes[kSecAttrCreationDate as String] as? Date
    }

    static func remove(_ name: String) {
        SecItemDelete(query(name) as CFDictionary)
    }

}

enum Attachments {
    static let maximumSize = 16_384

    static func read(_ url: URL) throws -> Packet {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: maximumSize + 1) ?? Data()
        guard data.count <= maximumSize else { throw AppIssue.oversized }
        return try JSONDecoder().decode(Packet.self, from: data)
    }

    static func file(_ packet: Packet, label: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: "LockIt", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let basename = "\(label) \(packet.session.uuidString.prefix(8)).lockit"
        let file = directory.appending(path: basename)
        try JSONEncoder().encode(packet).write(to: file, options: .atomic)
        return file
    }

}
