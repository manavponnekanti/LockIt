import CryptoKit
import Foundation

public enum ExchangeError: LocalizedError {
    case invalid, wrongSession, expired, missingKey, unexpected, alreadyHandled

    public var errorDescription: String? {
        switch self {
        case .invalid: "This attachment is invalid or was changed."
        case .wrongSession: "This attachment belongs to another setup."
        case .expired: "This attachment expired. Ask for a new invitation or recovery request."
        case .missingKey: "This Mac does not have the key for this attachment."
        case .unexpected: "This attachment is for a different step."
        case .alreadyHandled: "This attachment was already handled."
        }
    }
}

public typealias ExchangeKey = Curve25519.KeyAgreement.PrivateKey

/// What an attachment carries. Partner → setup: `reply`, `recoveryReply`, `editApproval`.
/// Setup → partner: `invitation`, `recoveryRequest`, `editRequest`. `recoveryPassword` only
/// travels inside recovery details. `invitation` and `editRequest` are sent in the clear.
public enum Kind: String, Codable, Sendable {
    case invitation, reply, recoveryRequest, recoveryReply, recoveryPassword
    case editRequest, editApproval

    var isClear: Bool { self == .invitation || self == .editRequest }
}

public struct Packet: Codable, Sendable {
    public let version: Int
    public let session: UUID
    public let kind: Kind
    public let body: Data
    public let encapsulatedKey: Data?

    public static let currentVersion = 2
    private static let cipher = HPKE.Ciphersuite.Curve25519_SHA256_ChachaPoly

    /// An unencrypted packet. Its provenance comes from the conversation it arrives in.
    private static func clear<Value: Encodable>(_ value: Value, as kind: Kind, session: UUID) throws -> Self {
        Self(version: currentVersion, session: session, kind: kind,
             body: try JSONEncoder().encode(value), encapsulatedKey: nil)
    }

    private func openClear<Value: Decodable>(_ type: Value.Type, as kind: Kind) throws -> Value {
        try require(kind, session: session)
        guard encapsulatedKey == nil else { throw ExchangeError.invalid }
        return try JSONDecoder().decode(type, from: body)
    }

    private static func validLabel(_ label: String) -> Bool {
        !label.isEmpty && label.utf8.count <= 120
    }

    public static func invitation(session: UUID, payload: Invitation) throws -> Self {
        try clear(payload, as: .invitation, session: session)
    }

    public func invitation(now: Date = .now) throws -> Invitation {
        let invite = try openClear(Invitation.self, as: .invitation)
        guard Self.validLabel(invite.device) else { throw ExchangeError.invalid }
        guard invite.expires > now else { throw ExchangeError.expired }
        _ = try ExchangeKey.PublicKey(rawRepresentation: invite.publicKey)
        if let recovery = invite.recovery { try recovery.validate() }
        return invite
    }

    public static func editRequest(session: UUID, payload: EditRequest) throws -> Self {
        try clear(payload, as: .editRequest, session: session)
    }

    public func editRequest(now: Date = .now) throws -> EditRequest {
        let request = try openClear(EditRequest.self, as: .editRequest)
        guard Self.validLabel(request.device) else { throw ExchangeError.invalid }
        guard request.expires > now else { throw ExchangeError.expired }
        _ = try ExchangeKey.PublicKey(rawRepresentation: request.publicKey)
        return request
    }

    public static func seal<Value: Encodable>(_ value: Value, as kind: Kind,
                                              session: UUID, to publicKey: Data,
                                              authenticatedBy senderKey: ExchangeKey? = nil) throws -> Self {
        guard !kind.isClear else { throw ExchangeError.invalid }
        let recipient = try ExchangeKey.PublicKey(rawRepresentation: publicKey)
        let info = context(version: currentVersion, session: session, kind: kind)
        var sender: HPKE.Sender
        if let senderKey {
            sender = try HPKE.Sender(recipientKey: recipient, ciphersuite: cipher, info: info,
                                     authenticatedBy: senderKey)
        } else {
            sender = try HPKE.Sender(recipientKey: recipient, ciphersuite: cipher, info: info)
        }
        let body = try sender.seal(JSONEncoder().encode(value))
        return Self(version: currentVersion, session: session, kind: kind, body: body,
                    encapsulatedKey: sender.encapsulatedKey)
    }

    public func open<Value: Decodable>(_ type: Value.Type, as kind: Kind,
                                       session: UUID, with key: ExchangeKey,
                                       authenticatedBy senderPublicKey: Data? = nil) throws -> Value {
        try require(kind, session: session)
        guard !kind.isClear, let encapsulatedKey else { throw ExchangeError.invalid }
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
        // Attachments from build 28 and earlier (version 1) used a different exchange.
        guard version == Self.currentVersion else { throw ExchangeError.invalid }
        guard session == expectedSession else { throw ExchangeError.wrongSession }
        guard kind == expectedKind else { throw ExchangeError.unexpected }
    }

    private static func context(version: Int, session: UUID, kind: Kind) -> Data {
        Data("LockIt/\(version)/\(session.uuidString)/\(kind.rawValue)".utf8)
    }
}

/// Sent in the clear. Its provenance comes from the conversation it arrives in.
public struct Invitation: Codable, Sendable {
    /// The setup Mac's key for this session.
    public let publicKey: Data
    public let expires: Date
    public let device: String
    /// Present when the setup Mac asked for the partner's recovery details.
    public let recovery: RecoveryRequest?

    public init(publicKey: Data, expires: Date, device: String, recovery: RecoveryRequest?) {
        self.publicKey = publicKey
        self.expires = expires
        self.device = device
        self.recovery = recovery
    }
}

/// A one-time key for the partner's recovery password, valid for a few minutes.
public struct RecoveryRequest: Codable, Sendable {
    public let publicKey: Data
    public let expires: Date

    public init(publicKey: Data, expires: Date) {
        self.publicKey = publicKey
        self.expires = expires
    }

    public func validate() throws {
        _ = try ExchangeKey.PublicKey(rawRepresentation: publicKey)
    }
}

public struct PIN: Codable, Sendable {
    public let digits: String

    /// A random four-digit PIN.
    public init() {
        var generator = SystemRandomNumberGenerator()
        digits = String(format: "%04d", Int.random(in: 0..<10_000, using: &generator))
    }

    public init(digits: String) {
        self.digits = digits
    }

    public var isValid: Bool {
        digits.utf8.count == 4 && digits.utf8.allSatisfy { (48...57).contains($0) }
    }
}

/// The partner's answer to an invitation: the PIN they now hold, their key, and optionally
/// their recovery details. Sealed to the invitation's key.
public struct PartnerReply: Codable, Sendable {
    public let pin: PIN
    public let partnerKey: Data
    public let recovery: RecoveryDetails?

    public init(pin: PIN, partnerKey: Data, recovery: RecoveryDetails?) {
        self.pin = pin
        self.partnerKey = partnerKey
        self.recovery = recovery
    }
}

/// The partner's recovery account. The password is sealed to the request's one-time key.
public struct RecoveryDetails: Codable, Sendable {
    /// The one-time key the password is sealed to, so it can be matched to its request.
    public let publicKey: Data
    public let account: String
    public let password: Packet

    public init(publicKey: Data, account: String, password: Packet) {
        self.publicKey = publicKey
        self.account = account
        self.password = password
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

/// Asks the partner to approve one edit of the device's Screen Time settings. Sent in the clear.
public struct EditRequest: Codable, Sendable {
    /// A one-time key for the approval. The setup Mac keeps its private half in memory only.
    public let publicKey: Data
    public let expires: Date
    public let device: String
    /// The setup session that set the PIN, when the setup Mac remembers it.
    public let setup: UUID?

    public init(publicKey: Data, expires: Date, device: String, setup: UUID?) {
        self.publicKey = publicKey
        self.expires = expires
        self.device = device
        self.setup = setup
    }
}

/// The partner's approval: the current PIN, sealed to the request's one-time key.
public struct EditApproval: Codable, Sendable {
    public let pin: PIN
    /// The setup session the PIN is filed under, so the setup Mac can remember the device.
    /// Absent in approvals from build 30.
    public let setup: UUID?

    public init(pin: PIN, setup: UUID?) {
        self.pin = pin
        self.setup = setup
    }
}
