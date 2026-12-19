import Foundation
import ScreenTimeExchange
import Security
import UniformTypeIdentifiers

extension UTType {
    static let lockItShare = UTType(exportedAs: "net.ponnekanti.lockit.exchange", conformingTo: .json)
}

enum AppIssue: LocalizedError {
    case keychain(OSStatus), oversized, missing, developerModeDisabled, notAttachment
    case wrongWindow(partner: Bool)

    var errorDescription: String? {
        switch self {
        case .keychain(let status): "Keychain is unavailable (\(status)). Unlock it and try again."
        case .oversized: "This attachment is too large for a Screen Time setup."
        case .missing: "That setup is no longer available."
        case .developerModeDisabled: "Enable Developer Mode in the LockIt menu to test locally."
        case .notAttachment: "That isn’t a LockIt attachment. Drop the .lockit file your partner sent."
        case .wrongWindow(let partner):
            partner ? "This attachment is for your partner. Open it in the Partner Mac window." :
                "This attachment is for the setup side. Open it in the Setup Mac window."
        }
    }
}

enum Vault {
    /// Items are stored under the bundle ID.
    private static let service = "net.ponnekanti.lockit"
    /// The name Keychain prompts show. macOS fixes it in each item’s access list when the item is created.
    private static let label = "LockIt"
    /// Builds 27 and earlier stored items under the pre-rename ID. They are copied to `service` the
    /// first time they’re read, and the original is kept until its PIN is removed. Never drop this
    /// fallback: held PINs that have never been read since still live only here.
    private static let legacyService = "com.local.lockit"

    private static func query(_ name: String, in service: String = service) -> [String: Any] {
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
            var item = match.merging(values) { _, new in new }
            item[kSecAttrLabel as String] = label
            let status = SecItemAdd(item as CFDictionary, nil)
            guard status == errSecSuccess else { throw AppIssue.keychain(status) }
        } else if result != errSecSuccess {
            throw AppIssue.keychain(result)
        }
    }

    static func get(_ name: String) throws -> Data {
        if let data = try read(name, in: service) { return data }
        guard let data = try read(name, in: legacyService) else { throw ExchangeError.missingKey }
        // Copy it under the new name so later reads don’t prompt for the old one. If the copy
        // fails, the original still works.
        try? put(data, as: name)
        return data
    }

    private static func read(_ name: String, in service: String) throws -> Data? {
        var match = query(name, in: service)
        match[kSecReturnData as String] = true
        match[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let result = SecItemCopyMatching(match as CFDictionary, &item)
        guard result != errSecItemNotFound else { return nil }
        guard result == errSecSuccess, let data = item as? Data else { throw AppIssue.keychain(result) }
        return data
    }

    /// When the item was first stored: the older copy’s date, if it was copied from the old name.
    static func creationDate(_ name: String) -> Date? {
        [legacyService, service].compactMap { service -> Date? in
            var match = query(name, in: service)
            match[kSecReturnAttributes as String] = true
            match[kSecMatchLimit as String] = kSecMatchLimitOne
            var item: CFTypeRef?
            guard SecItemCopyMatching(match as CFDictionary, &item) == errSecSuccess,
                  let attributes = item as? [String: Any] else { return nil }
            return attributes[kSecAttrCreationDate as String] as? Date
        }.min()
    }

    /// Removes the item under both names.
    static func remove(_ name: String) {
        SecItemDelete(query(name) as CFDictionary)
        SecItemDelete(query(name, in: legacyService) as CFDictionary)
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

    /// Reads a dropped attachment: a file, or a file promise from an app such as Messages.
    static func packet(from provider: NSItemProvider) async throws -> Packet {
        for type in [UTType.lockItShare, .json] where provider.hasItemConformingToTypeIdentifier(type.identifier) {
            return try await withCheckedThrowingContinuation { continuation in
                // The copy is valid only inside the handler, so read it there.
                _ = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, error in
                    continuation.resume(with: Result {
                        guard let url else { throw error ?? AppIssue.notAttachment }
                        return try read(url)
                    })
                }
            }
        }
        guard provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) else {
            throw AppIssue.notAttachment
        }
        let url: URL = try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadObject(ofClass: URL.self) { url, error in
                continuation.resume(with: Result {
                    guard let url else { throw error ?? AppIssue.notAttachment }
                    return url
                })
            }
        }
        guard url.isFileURL else { throw AppIssue.notAttachment }
        do { return try read(url) } catch is DecodingError { throw AppIssue.notAttachment }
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
