import CryptoKit
import Foundation
import Security

public enum ExchangeError: LocalizedError {
    case invalid, wrongSession, random, expired, missingKey, unexpected, alreadyHandled

    public var errorDescription: String? {
        switch self {
        case .invalid: "This attachment is invalid or was changed."
        case .wrongSession: "This attachment belongs to another setup."
        case .random: "macOS could not generate a secure random value."
        case .expired: "This attachment expired. Ask for a new invitation or recovery request."
        case .missingKey: "This Mac does not have the key for this attachment."
        case .unexpected: "This attachment is for a different step."
        case .alreadyHandled: "This attachment was already handled."
        }
    }
}

public typealias ExchangeKey = Curve25519.KeyAgreement.PrivateKey

public enum Kind: String, Codable, Sendable {
    case invitation, join, pin, receipt, localPIN
    case enrollmentRequest, enrollmentReply, enrollmentPassword
}

public struct Packet: Codable, Sendable {
    public let version: Int
    public let session: UUID
    public let kind: Kind
    public let body: Data
    public let encapsulatedKey: Data?

    private static let cipher = HPKE.Ciphersuite.Curve25519_SHA256_ChachaPoly

    public static func invitation(session: UUID, payload: Invitation) throws -> Self {
        Self(version: 1, session: session, kind: .invitation,
             body: try JSONEncoder().encode(payload), encapsulatedKey: nil)
    }

    public func invitation(now: Date = .now) throws -> Invitation {
        try require(.invitation, session: session)
        guard encapsulatedKey == nil else { throw ExchangeError.invalid }
        let invite = try JSONDecoder().decode(Invitation.self, from: body)
        guard !invite.device.isEmpty, invite.device.utf8.count <= 120 else { throw ExchangeError.invalid }
        guard invite.expires > now else { throw ExchangeError.expired }
        _ = try ExchangeKey.PublicKey(rawRepresentation: invite.publicKey)
        return invite
    }

    public static func seal<Value: Encodable>(_ value: Value, as kind: Kind,
                                              session: UUID, to publicKey: Data,
                                              authenticatedBy senderKey: ExchangeKey? = nil) throws -> Self {
        guard kind != .invitation else { throw ExchangeError.invalid }
        let recipient = try ExchangeKey.PublicKey(rawRepresentation: publicKey)
        let info = context(version: 1, session: session, kind: kind)
        var sender: HPKE.Sender
        if let senderKey {
            sender = try HPKE.Sender(recipientKey: recipient, ciphersuite: cipher, info: info,
                                     authenticatedBy: senderKey)
        } else {
            sender = try HPKE.Sender(recipientKey: recipient, ciphersuite: cipher, info: info)
        }
        let body = try sender.seal(JSONEncoder().encode(value))
        return Self(version: 1, session: session, kind: kind, body: body,
                    encapsulatedKey: sender.encapsulatedKey)
    }

    public func open<Value: Decodable>(_ type: Value.Type, as kind: Kind,
                                       session: UUID, with key: ExchangeKey,
                                       authenticatedBy senderPublicKey: Data? = nil) throws -> Value {
        try require(kind, session: session)
        guard kind != .invitation, let encapsulatedKey else { throw ExchangeError.invalid }
        let info = Self.context(version: version, session: session, kind: kind)
        var recipient: HPKE.Recipient
        if let senderPublicKey {
            let sender = try ExchangeKey.PublicKey(rawRepresentation: senderPublicKey)
            recipient = try HPKE.Recipient(privateKey: key, ciphersuite: Self.cipher, info: info,
                                           encapsulatedKey: encapsulatedKey, authenticatedBy: sender)
        } else {
            recipient = try HPKE.Recipient(privateKey: key, ciphersuite: Self.cipher, info: info,
                                           encapsulatedKey: encapsulatedKey)
        }
        let plaintext: Data
        do {
            plaintext = try recipient.open(body)
        } catch {
            throw ExchangeError.invalid
        }
        return try JSONDecoder().decode(type, from: plaintext)
    }

    private func require(_ expectedKind: Kind, session expectedSession: UUID) throws {
        guard version == 1 else { throw ExchangeError.invalid }
        guard session == expectedSession else { throw ExchangeError.wrongSession }
        guard kind == expectedKind else { throw ExchangeError.unexpected }
    }

    private static func context(version: Int, session: UUID, kind: Kind) -> Data {
        Data("LockIt/\(version)/\(session.uuidString)/\(kind.rawValue)".utf8)
    }
}

public struct Invitation: Codable, Sendable {
    public let publicKey: Data
    public let expires: Date
    public let device: String

    public init(publicKey: Data, expires: Date, device: String) {
        self.publicKey = publicKey
        self.expires = expires
        self.device = device
    }
}

public struct PublicKey: Codable, Sendable {
    public let bytes: Data

    public init(bytes: Data) {
        self.bytes = bytes
    }
}

public struct PIN: Codable, Sendable {
    public let digits: String
    public let challenge: Data

    public init() throws {
        var generator = SystemRandomNumberGenerator()
        digits = String(format: "%04d", Int.random(in: 0..<10_000, using: &generator))
        var bytes = [UInt8](repeating: 0, count: 32)
        let result = bytes.withUnsafeMutableBytes {
            SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!)
        }
        guard result == errSecSuccess else { throw ExchangeError.random }
        challenge = Data(bytes)
    }

    public var isValid: Bool {
        digits.utf8.count == 4 && digits.utf8.allSatisfy { (48...57).contains($0) }
            && challenge.count == 32
    }
}

public struct Receipt: Codable, Sendable {
    public let challenge: Data

    public init(challenge: Data) {
        self.challenge = challenge
    }
}

public struct EnrollmentRequest: Codable, Sendable {
    public let publicKey: Data
    public let expires: Date

    public init(publicKey: Data, expires: Date) {
        self.publicKey = publicKey
        self.expires = expires
    }
}

public struct EnrollmentReply: Codable, Sendable {
    public let publicKey: Data
    public let account: String
    public let encryptedPassword: Packet

    public init(publicKey: Data, account: String, encryptedPassword: Packet) {
        self.publicKey = publicKey
        self.account = account
        self.encryptedPassword = encryptedPassword
    }

    public static func validAccount(_ account: String) -> Bool {
        valid(account, maximumLength: 320)
    }

    public static func validPassword(_ password: String) -> Bool {
        valid(password, maximumLength: 1024)
    }

    private static func valid(_ field: String, maximumLength: Int) -> Bool {
        !field.isEmpty && field.utf8.count <= maximumLength
            && field.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
    }
}

