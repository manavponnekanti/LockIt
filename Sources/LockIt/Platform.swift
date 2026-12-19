import Foundation
import ScreenTimeExchange
import Security
import UniformTypeIdentifiers

extension UTType {
    static let lockItShare = UTType(exportedAs: "net.ponnekanti.lockit.exchange", conformingTo: .json)
}

enum AppIssue: LocalizedError {
    case oversized, missing, developerModeDisabled, notAttachment, editEnded
    case wrongWindow(partner: Bool)

    var errorDescription: String? {
        switch self {
        case .oversized: "This attachment is too large for a Screen Time setup."
        case .missing: "That setup is no longer available."
        case .developerModeDisabled: "Enable Developer Mode in the LockIt menu to test locally."
        case .editEnded: "This approval is for an edit that has ended. To make more changes, send a new edit request."
        case .notAttachment: "That isn’t a LockIt attachment. Drop the .lockit file your partner sent."
        case .wrongWindow(let partner):
            partner ? "This attachment is for your partner. Open it in the Partner Mac window." :
                "This attachment is for the setup side. Open it in the Setup Mac window."
        }
    }
}

/// Builds 28 and earlier kept held PINs and keys in the login Keychain. Build 29 moves each held
/// PIN into the settings archive on first launch (`Setup.migrateLegacyArchives`) and then deletes
/// the items. Nothing new is written here.
enum LegacyKeychain {
    /// Build 23–28 items, then the pre-rename items from build 22 and earlier.
    private static let services = ["net.ponnekanti.lockit", "com.local.lockit"]

    private static func query(_ name: String, in service: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: name
        ]
    }

    enum Lookup { case found(Data), missing, unavailable }

    /// The item's data. `unavailable` means it exists but couldn't be read, for example
    /// because Keychain access was denied, so the caller should try again later.
    static func read(_ name: String) -> Lookup {
        var unavailable = false
        for service in services {
            var match = query(name, in: service)
            match[kSecReturnData as String] = true
            match[kSecMatchLimit as String] = kSecMatchLimitOne
            var item: CFTypeRef?
            let status = SecItemCopyMatching(match as CFDictionary, &item)
            if status == errSecSuccess, let data = item as? Data { return .found(data) }
            if status != errSecItemNotFound { unavailable = true }
        }
        return unavailable ? .unavailable : .missing
    }

    /// When the item was first stored, across both names.
    static func creationDate(_ name: String) -> Date? {
        services.compactMap { service -> Date? in
            var match = query(name, in: service)
            match[kSecReturnAttributes as String] = true
            match[kSecMatchLimit as String] = kSecMatchLimitOne
            var item: CFTypeRef?
            guard SecItemCopyMatching(match as CFDictionary, &item) == errSecSuccess,
                  let attributes = item as? [String: Any] else { return nil }
            return attributes[kSecAttrCreationDate as String] as? Date
        }.min()
    }

    static func remove(_ name: String) {
        for service in services { SecItemDelete(query(name, in: service) as CFDictionary) }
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
