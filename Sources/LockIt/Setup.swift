import Foundation
import Observation
import ScreenTimeExchange

enum Step: String, Codable {
    case invitation, awaitingReceipt, pinReady, verifyPIN, complete
    case offerEnrollment, awaitingEnrollmentReply, confirmEnrollment

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let value = try container.decode(String.self)
        switch value {
        // These steps were only reached after the user confirmed PIN entry.
        case "recoveryCheck", "recoveryRequest", "verifyRecovery": self = .complete
        // Builds 22–23 checked the password field before creating the request; that step is gone.
        case "checkEnrollmentField": self = .offerEnrollment
        default:
            guard let step = Self(rawValue: value) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown setup step")
            }
            self = step
        }
    }
}

enum DeviceKind: String, Codable {
    case iPhone, iPad

    var name: String { rawValue }
}

struct HostSetup: Codable {
    let id: UUID
    let device: String
    let expires: Date
    var deviceKind: DeviceKind = .iPhone
    var step: Step = .invitation
    var packet: Packet?
    var localPIN: Packet?
    var partnerKey: Data?
    var enrollmentExpires: Date?
    /// Whether Apple Account recovery was linked during this setup.
    var recoveryLinked: Bool?
}

extension HostSetup {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        device = try container.decode(String.self, forKey: .device)
        expires = try container.decode(Date.self, forKey: .expires)
        deviceKind = try container.decodeIfPresent(DeviceKind.self, forKey: .deviceKind) ?? .iPhone
        step = try container.decode(Step.self, forKey: .step)
        if step != .complete {
            packet = try container.decodeIfPresent(Packet.self, forKey: .packet)
            localPIN = try container.decodeIfPresent(Packet.self, forKey: .localPIN)
            partnerKey = try container.decodeIfPresent(Data.self, forKey: .partnerKey)
            enrollmentExpires = try container.decodeIfPresent(Date.self, forKey: .enrollmentExpires)
        }
        recoveryLinked = try container.decodeIfPresent(Bool.self, forKey: .recoveryLinked)
    }
}

struct PartnerSetup: Codable, Identifiable {
    let id: UUID
    let invite: Invitation
    var receipt: Packet?
    var addedAt: Date?
}

struct Archive: Codable {
    var host: HostSetup?
    var partners: [PartnerSetup] = []
}

@MainActor
@Observable
final class Setup {
    enum Page { case home, host, join, received, held, enrollment }
    enum Mode {
        case regular, practice, iPhoneTest, iPadTest
        /// Types on a real device but never submits recovery details.
        var isDeviceTest: Bool { self == .iPhoneTest || self == .iPadTest }
    }
    /// Screen Time preparation pages shown before the invitation is created.
    enum Prep: Int, CaseIterable { case shareAcrossDevices, temporaryPasscode, appLimits, name }
    /// PIN entry pages, shown once the receipt has arrived.
    enum Entry: Int, CaseIterable { case connect, openPrompt, enter }
    /// Which roles this instance plays. The regular app plays both; a local test runs each side
    /// in its own window with its own archive, so attachments travel between them as in real use.
    enum Side { case both, setup, partner }

    /// The two sides of a local test.
    @MainActor struct LocalTest {
        let setup: Setup
        let partner: Setup
        var busy: Bool { setup.busy || partner.busy }
    }

    let mode: Mode
    let side: Side
    /// The other side of a local test.
    private weak var counterpart: Setup?
    let keyboard: BluetoothKeyboard
    var isLocal: Bool { mode != .regular }
    private(set) var developerModeEnabled = false
    var selectingTest = false
    private(set) var localTest: LocalTest?
    var page = Page.home
    var importing = false
    /// Whether the partner has shared their reply and is waiting for the encrypted PIN.
    var awaitingPIN = false
    /// Whether the partner, after returning the receipt, is waiting for a recovery request.
    var providingRecovery = false
    /// The device whose PIN the partner just received.
    private(set) var receivedDevice = ""
    /// Whether a file is being dragged over this side's window.
    var dropTargeted = false
    /// Whether the pointer is over the prepared attachment's file tile.
    var fileHovered = false
    var ending = false
    var removing: PartnerSetup?
    private(set) var saved = Archive()
    private(set) var share: URL?
    private(set) var notice = ""
    private(set) var busy = false
    private(set) var displayedPIN: String?
    private(set) var displayedID: UUID?
    private(set) var enrollmentAccountFilled = false
    private(set) var pinFilled = false
    var prep = Prep.shareAcrossDevices
    var entry = Entry.connect
    var currentPasscode = ""
    var enrollmentAccount: String? { receivedEnrollment?.account }
    var device = ""
    /// Labels only; input is identical for iPhone and iPad. Test modes still keep separate archives.
    var deviceKind = DeviceKind.iPhone
    var setupDevice: DeviceKind { saved.host?.deviceKind ?? deviceKind }
    var account = ""
    var password = ""
    private var invitation: (UUID, Invitation)?
    private var enrollmentRequest: (session: UUID, request: EnrollmentRequest)?
    /// The one-time key for the partner's recovery password. Memory only: quitting abandons the request.
    private var enrollmentKey: ExchangeKey?
    static let enrollmentLifetime: TimeInterval = 5 * 60

    /// True while a recovery request can still accept and use a reply.
    func enrollmentActive(at date: Date = .now) -> Bool {
        guard enrollmentKey != nil, let expiry = saved.host?.enrollmentExpires else { return false }
        return expiry > date
    }
    var enrollmentExpiry: Date? { saved.host?.enrollmentExpires }
    /// When the partner's received request expires, for display.
    var partnerRequestExpiry: Date? { enrollmentRequest?.request.expires }
    private var receivedEnrollment: EnrollmentReply?
    private var practiceSecrets: [String: Data] = [:]
    private let preferences: UserDefaults
    private static let developerModeKey = "LockIt.developerMode"

    /// Asks for Bluetooth permission at launch whenever macOS hasn't recorded a decision.
    /// Each ad-hoc-signed build counts as a new app, so this can recur after an update.
    func requestBluetoothAtLaunch() {
        guard mode == .regular else { return }
        keyboard.refreshAuthorization()
        if keyboard.authorization == .notDetermined { keyboard.requestAccess() }
    }

    /// The combined archive: the regular app, or a device test's setup side.
    private static func archiveKey(_ mode: Mode) -> String? {
        switch mode {
        case .regular: "LockIt.setup.v1"
        case .practice: nil
        case .iPhoneTest: "LockIt.iPhoneTest.v1"
        case .iPadTest: "LockIt.iPadTest.v1"
        }
    }

    /// A device test's partner side keeps its Test PINs apart from the setup side.
    private var archiveKey: String? {
        guard let key = Self.archiveKey(mode) else { return nil }
        return side == .partner ? key.replacingOccurrences(of: ".v1", with: ".partner.v1") : key
    }

    init(mode: Mode = .regular, side: Side = .both, preferences: UserDefaults = .standard,
         keyboard: BluetoothKeyboard = BluetoothKeyboard()) {
        self.mode = mode
        self.side = side
        self.keyboard = keyboard
        self.preferences = preferences
        if mode == .regular { Self.migrateLegacyDefaults(into: preferences) }
        developerModeEnabled = mode == .regular && preferences.bool(forKey: Self.developerModeKey)
        loadArchive()
    }

    private func loadArchive() {
        guard let archiveKey else { return }
        let combined = Self.archiveKey(mode)
        // Before build 28 a device test kept both sides in one archive. The partner side takes over
        // its Test PINs (they may still be active on a device); the setup side then drops its copy.
        if side == .partner, preferences.data(forKey: archiveKey) == nil, let combined,
           let data = preferences.data(forKey: combined),
           let archive = try? JSONDecoder().decode(Archive.self, from: data) {
            saved.partners = archive.partners
            try? persist()
            return
        }
        if let data = preferences.data(forKey: archiveKey),
           let archive = try? JSONDecoder().decode(Archive.self, from: data) {
            saved = archive
            if side == .setup, !saved.partners.isEmpty, let combined,
               preferences.data(forKey: combined.replacingOccurrences(of: ".v1", with: ".partner.v1")) != nil {
                saved.partners = []
                try? persist()
            }
            if let host = saved.host, host.step == .complete {
                dropSecret(keyName(host.id, "host"))
                dropSecret(keyName(host.id, "recovery"))
                dropSecret(keyName(host.id, "enrollment"))
                try? persist()
            }
        }
    }

    /// Builds 22 and earlier used the bundle ID `com.local.lockit`, so their settings live in that
    /// defaults domain. Copy them once; the old domain is left untouched.
    private static func migrateLegacyDefaults(into preferences: UserDefaults) {
        let legacyDomain = "com.local.lockit"
        let migratedKey = "LockIt.migratedLegacyDefaults"
        guard Bundle.main.bundleIdentifier != legacyDomain, !preferences.bool(forKey: migratedKey),
              let legacy = UserDefaults(suiteName: legacyDomain) else { return }
        for key in ["LockIt.setup.v1", "LockIt.iPhoneTest.v1", "LockIt.iPadTest.v1", developerModeKey]
        where preferences.object(forKey: key) == nil {
            if let value = legacy.object(forKey: key) { preferences.set(value, forKey: key) }
        }
        preferences.set(true, forKey: migratedKey)
    }

    private func persist() throws {
        if let archiveKey {
            preferences.set(try JSONEncoder().encode(saved), forKey: archiveKey)
        }
    }

    private func keyName(_ session: UUID, _ role: String) -> String {
        let prefix = isLocal ? "test." : ""
        return "\(prefix)\(session.uuidString).\(role)"
    }

    private func storeSecret(_ data: Data, as name: String) throws {
        if mode == .practice { practiceSecrets[name] = data }
        else { try Vault.put(data, as: name) }
    }

    private func readSecret(_ name: String) throws -> Data {
        if mode != .practice { return try Vault.get(name) }
        guard let value = practiceSecrets[name] else { throw ExchangeError.missingKey }
        return value
    }

    private func dropSecret(_ name: String) {
        if mode == .practice { practiceSecrets[name] = nil }
        else { Vault.remove(name) }
    }

    private func exchangeKey(_ name: String) throws -> ExchangeKey {
        try ExchangeKey(rawRepresentation: readSecret(name))
    }

    func setDeveloperMode(_ enabled: Bool) {
        guard mode == .regular, localTest?.busy != true else { return }
        developerModeEnabled = enabled
        preferences.set(enabled, forKey: Self.developerModeKey)
        if !enabled {
            selectingTest = false
            exitTest()
        }
    }

    func exitTest() {
        if localTest != nil { keyboard.stop() }
        localTest = nil
    }

    /// Starts a local test as two windows, one per side, from the first setup page.
    func startTest(_ mode: Mode) throws {
        guard developerModeEnabled else { throw AppIssue.developerModeDisabled }
        guard mode != .regular, localTest == nil, !busy else { throw ExchangeError.unexpected }
        // The partner side loads first so it can take over Test PINs from an older combined archive.
        let partner = Setup(mode: mode, side: .partner, preferences: preferences, keyboard: keyboard)
        let test = Setup(mode: mode, side: .setup, preferences: preferences, keyboard: keyboard)
        partner.counterpart = test
        test.counterpart = partner
        test.deviceKind = mode == .iPadTest ? .iPad : .iPhone
        test.device = "Test \(test.deviceKind.name)"
        test.beginHost()
        localTest = LocalTest(setup: test, partner: partner)
        selectingTest = false
    }

    /// Opens an attachment from Finder in the window for the side that handles it.
    func openFromSystem(_ url: URL) throws {
        let packet = try Attachments.read(url)
        guard let test = localTest else { return try open(packet) }
        try (Self.partnerKinds.contains(packet.kind) ? test.partner : test.setup).open(packet)
    }

    /// Attachments the partner opens; the rest are opened by the setup side.
    private static let partnerKinds: Set<Kind> = [.invitation, .pin, .enrollmentRequest]

    func go(_ page: Page) {
        self.page = page
        awaitingPIN = false
        providingRecovery = false
        notice = ""
        share = nil
        fileHovered = false
        displayedPIN = nil
        displayedID = nil
        if page != .enrollment {
            account = ""
            password = ""
        }
        if page == .held { backfillHeldDates() }
    }

    func beginHost() {
        if saved.host == nil { prep = .shareAcrossDevices }
        entry = .connect
        go(.host)
    }

    func report(_ error: Error) {
        if let error = error as? LocalizedError, let message = error.errorDescription {
            notice = message
        } else {
            notice = "This step could not be completed. Check the attachment and try again."
        }
    }

    func createHost() throws {
        let label = device.trimmingCharacters(in: .whitespacesAndNewlines)
        guard saved.host == nil else { throw ExchangeError.unexpected }
        guard !label.isEmpty, label.utf8.count <= 120 else {
            notice = "Enter a name for the device."
            return
        }

        let id = UUID()
        let key = ExchangeKey()
        let expires = Date.now.addingTimeInterval(48 * 60 * 60)
        let invite = Invitation(publicKey: key.publicKey.rawRepresentation, expires: expires, device: label)
        let packet = try Packet.invitation(session: id, payload: invite)
        try storeSecret(key.rawRepresentation, as: keyName(id, "host"))
        saved.host = HostSetup(id: id, device: label, expires: expires, deviceKind: deviceKind, packet: packet)
        try persist()
        try prepare(packet, "Invitation")
    }

    func open(_ url: URL) throws {
        try open(Attachments.read(url))
    }

    func open(_ packet: Packet) throws {
        guard !busy else { return }
        switch (side, Self.partnerKinds.contains(packet.kind)) {
        case (.setup, true): throw AppIssue.wrongWindow(partner: true)
        case (.partner, false): throw AppIssue.wrongWindow(partner: false)
        default: break
        }
        // A test accepts only invitations from its own setup side; other packets must match its archive.
        if isLocal, packet.kind == .invitation,
           (counterpart?.saved.host?.id ?? saved.host?.id) != packet.session { throw ExchangeError.wrongSession }
        switch packet.kind {
        case .invitation:
            guard saved.host?.id != packet.session else {
                notice = "Share this invitation with your partner. It opens on their Mac."
                return
            }
            let invite = try packet.invitation()
            invitation = (packet.session, invite)
            go(.join)
        case .join, .receipt, .enrollmentReply:
            try receiveHost(packet)
        case .pin:
            try receivePartner(packet)
        case .enrollmentRequest:
            try receiveEnrollmentRequest(packet)
        case .localPIN, .enrollmentPassword:
            throw ExchangeError.unexpected
        }
    }

    var joiningName: String { invitation?.1.device ?? "your partner’s device" }

    func join() throws {
        guard let (id, invite) = invitation else { throw AppIssue.missing }
        _ = try Packet.invitation(session: id, payload: invite).invitation()
        let name = keyName(id, "partner")
        let key: ExchangeKey
        if saved.partners.contains(where: { $0.id == id }) {
            key = try exchangeKey(name)
        } else {
            key = ExchangeKey()
            try storeSecret(key.rawRepresentation, as: name)
            saved.partners.append(PartnerSetup(id: id, invite: invite))
            try persist()
        }
        let response = try Packet.seal(PublicKey(bytes: key.publicKey.rawRepresentation), as: .join,
                                       session: id, to: invite.publicKey)
        try prepare(response, "Accept invitation")
    }

    private func receiveHost(_ packet: Packet) throws {
        guard var host = saved.host, host.id == packet.session else { throw ExchangeError.wrongSession }
        guard host.step != .complete else { throw ExchangeError.alreadyHandled }
        if host.step == .invitation && host.expires <= .now { throw ExchangeError.expired }
        go(.host)
        switch (host.step, packet.kind) {
        case (.invitation, .join):
            let key = try exchangeKey(keyName(host.id, "host"))
            let partner = try packet.open(PublicKey.self, as: .join, session: host.id, with: key)
            let pin = try PIN()
            let outgoing = try Packet.seal(pin, as: .pin, session: host.id, to: partner.bytes)
            host.localPIN = try Packet.seal(pin, as: .localPIN, session: host.id, to: key.publicKey.rawRepresentation)
            host.partnerKey = partner.bytes
            host.packet = outgoing
            host.step = .awaitingReceipt
            saved.host = host
            try persist()
            try prepare(outgoing, "Encrypted PIN")
        case (.awaitingReceipt, .receipt):
            let key = try exchangeKey(keyName(host.id, "host"))
            let receipt = try packet.open(Receipt.self, as: .receipt, session: host.id, with: key)
            guard let stored = host.localPIN else { throw AppIssue.missing }
            let pin = try stored.open(PIN.self, as: .localPIN, session: host.id, with: key)
            guard pin.isValid, receipt.challenge == pin.challenge else { throw ExchangeError.invalid }
            host.step = .pinReady
            host.packet = nil
            saved.host = host
            try persist()
        case (.awaitingEnrollmentReply, .enrollmentReply):
            guard let expiry = host.enrollmentExpires, expiry > .now else { throw ExchangeError.expired }
            guard let partnerKey = host.partnerKey else { throw ExchangeError.unexpected }
            let key = try exchangeKey(keyName(host.id, "host"))
            let reply = try packet.open(EnrollmentReply.self, as: .enrollmentReply, session: host.id,
                                        with: key, authenticatedBy: partnerKey)
            guard let enrollmentKey else { throw ExchangeError.expired }
            guard reply.publicKey == enrollmentKey.publicKey.rawRepresentation,
                  reply.encryptedPassword.kind == .enrollmentPassword,
                  reply.encryptedPassword.session == host.id,
                  EnrollmentReply.validAccount(reply.account) else { throw ExchangeError.invalid }
            receivedEnrollment = reply
        case (.offerEnrollment, .join) where host.partnerKey == nil:
            let key = try exchangeKey(keyName(host.id, "host"))
            let partner = try packet.open(PublicKey.self, as: .join, session: host.id, with: key)
            _ = try ExchangeKey.PublicKey(rawRepresentation: partner.bytes)
            host.partnerKey = partner.bytes
            saved.host = host
            try persist()
        default:
            throw ExchangeError.unexpected
        }
    }

    private func receivePartner(_ packet: Packet) throws {
        guard let index = saved.partners.firstIndex(where: { $0.id == packet.session }) else {
            throw ExchangeError.wrongSession
        }
        let partner = saved.partners[index]
        let key = try exchangeKey(keyName(partner.id, "partner"))
        let pin = try packet.open(PIN.self, as: .pin, session: partner.id, with: key)
        guard pin.isValid else { throw ExchangeError.invalid }
        go(.received)
        receivedDevice = partner.invite.device
        if let receipt = partner.receipt {
            try prepare(receipt, "PIN receipt")
            notice = "This PIN was already saved. Its receipt is ready to share again."
            return
        }
        let receipt = try Packet.seal(Receipt(challenge: pin.challenge), as: .receipt,
                                      session: partner.id, to: partner.invite.publicKey)
        try storeSecret(Data(pin.digits.utf8), as: keyName(partner.id, "held"))
        saved.partners[index].receipt = receipt
        saved.partners[index].addedAt = .now
        try persist()
        try prepare(receipt, "PIN receipt")
    }

    /// Prepares a held PIN's receipt again, for a partner who still needs it.
    func shareReceipt(_ partner: PartnerSetup) throws {
        guard let receipt = partner.receipt else { throw AppIssue.missing }
        go(.received)
        receivedDevice = partner.invite.device
        try prepare(receipt, "PIN receipt")
    }

    /// Orders every page of both roles, so a change of page can slide forward or back.
    var flowPosition: Int {
        switch page {
        case .home: return 0
        case .host:
            guard let host = saved.host else { return 10 + prep.rawValue }
            switch host.step {
            case .invitation: return 20
            case .awaitingReceipt: return 21
            case .pinReady, .verifyPIN: return 30 + entry.rawValue
            case .offerEnrollment: return 40
            case .awaitingEnrollmentReply: return receivedEnrollment == nil ? 41 : 42
            case .confirmEnrollment: return 43
            case .complete: return 50
            }
        case .join: return awaitingPIN ? 61 : 60
        case .received: return providingRecovery ? 71 : 70
        case .enrollment: return 80
        case .held: return 90
        }
    }

    @ObservationIgnored private var shownPosition: Int?
    @ObservationIgnored private var movingForward = true

    /// Whether the page now shown follows the previous one. Read while drawing, so the
    /// incoming page knows which side to slide in from.
    func isMovingForward(to position: Int) -> Bool {
        if let shown = shownPosition, shown != position { movingForward = position > shown }
        shownPosition = position
        return movingForward
    }

    private func backfillHeldDates() {
        guard mode != .practice else { return }
        var changed = false
        for index in saved.partners.indices {
            let partner = saved.partners[index]
            guard partner.receipt != nil, partner.addedAt == nil,
                  let date = Vault.creationDate(keyName(partner.id, "held")) else { continue }
            saved.partners[index].addedAt = date
            changed = true
        }
        if changed { try? persist() }
    }

    func showPIN(_ partner: PartnerSetup) throws {
        if displayedID == partner.id { displayedID = nil; displayedPIN = nil; return }
        displayedPIN = String(decoding: try readSecret(keyName(partner.id, "held")), as: UTF8.self)
        displayedID = partner.id
    }

    func removeHeld(_ partner: PartnerSetup) throws {
        dropSecret(keyName(partner.id, "held"))
        dropSecret(keyName(partner.id, "partner"))
        saved.partners.removeAll { $0.id == partner.id }
        displayedPIN = nil
        displayedID = nil
        try persist()
    }

    func resumeSharing() throws {
        guard let host = saved.host, let packet = host.packet else { throw AppIssue.missing }
        let label: String = switch packet.kind {
        case .invitation: "Invitation"
        case .pin: "Encrypted PIN"
        case .enrollmentRequest: "Recovery setup request"
        default: throw ExchangeError.unexpected
        }
        try prepare(packet, label)
    }

    private func prepare(_ packet: Packet, _ label: String) throws {
        share = try Attachments.file(packet, label: label)
    }

    /// Types text on the connected device after a short countdown, or simulates it in practice.
    private func typeOnDevice(_ text: String) async throws {
        guard BluetoothKeyboard.accepts(text) else { throw BluetoothKeyboard.Issue.unsupportedText }
        try await countdown()
        guard mode != .practice else { return }
        try await keyboard.type(text)
    }

    /// Counts down before typing. Practice counts down too but needs no connection.
    private func countdown() async throws {
        if mode != .practice { try keyboard.requireConnection() }
        for remaining in (1...2).reversed() {
            notice = "Typing in \(remaining)…"
            try await Task.sleep(for: .seconds(1))
        }
        notice = "Typing…"
    }

    private func withBusy(_ action: () async throws -> Void) async throws {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do { try await action() }
        catch { notice = ""; throw error }
    }

    /// Types the device's current Screen Time passcode, which the user enters on this Mac.
    func typeCurrentPasscode() async throws {
        let digits = currentPasscode.trimmingCharacters(in: .whitespaces)
        guard !digits.isEmpty, digits.utf8.count <= 16, digits.utf8.allSatisfy({ (48...57).contains($0) }) else {
            notice = "Enter the current passcode’s digits."
            return
        }
        try await withBusy {
            try await typeOnDevice(digits)
            currentPasscode = ""
            notice = mode == .practice ? "Typing simulated." : "Current passcode typed."
        }
    }

    private func localPINDigits(_ host: HostSetup) throws -> String {
        guard let local = host.localPIN else { throw ExchangeError.unexpected }
        let key = try exchangeKey(keyName(host.id, "host"))
        let pin = try local.open(PIN.self, as: .localPIN, session: host.id, with: key)
        guard pin.isValid else { throw ExchangeError.invalid }
        return pin.digits
    }

    /// Types the new PIN once, into the first new passcode prompt.
    func fillPIN() async throws {
        guard let host = saved.host, host.step == .pinReady || host.step == .verifyPIN else { throw ExchangeError.unexpected }
        try await withBusy {
            try await typeOnDevice(localPINDigits(host))
            pinFilled = true
            notice = mode == .practice ? "PIN decoded and entry simulated." :
                "When asked to re-enter the passcode, choose Repeat PIN."
        }
    }

    /// Types the new PIN again, into the confirmation prompt.
    func repeatPIN() async throws {
        guard var host = saved.host, host.step == .pinReady || host.step == .verifyPIN else { throw ExchangeError.unexpected }
        try await withBusy {
            try await typeOnDevice(localPINDigits(host))
            if host.step != .verifyPIN {
                host.step = .verifyPIN
                saved.host = host
                try persist()
            }
            notice = mode == .practice ? "Both entries simulated." :
                "Continue only if the device accepted both entries."
        }
    }

    func verifyPIN() throws {
        guard var host = saved.host, host.step == .verifyPIN else { throw ExchangeError.unexpected }
        host.localPIN = nil
        if isLocal, host.partnerKey == nil, let key = try? exchangeKey(keyName(host.id, "partner")) {
            host.partnerKey = key.publicKey.rawRepresentation
        }
        host.step = .offerEnrollment
        saved.host = host
        pinFilled = false
        notice = ""
        try persist()
    }

    func startEnrollment() throws {
        guard var host = saved.host, host.partnerKey != nil,
              [.offerEnrollment, .awaitingEnrollmentReply, .confirmEnrollment].contains(host.step) else {
            throw ExchangeError.unexpected
        }
        dropSecret(keyName(host.id, "enrollment")) // Builds 25 and earlier kept this key in Keychain.
        enrollmentAccountFilled = false
        receivedEnrollment = nil
        go(.host)
        let key = ExchangeKey()
        let expires = Date.now.addingTimeInterval(Self.enrollmentLifetime)
        let request = EnrollmentRequest(publicKey: key.publicKey.rawRepresentation, expires: expires)
        let hostKey = try exchangeKey(keyName(host.id, "host"))
        let packet = try Packet.seal(request, as: .enrollmentRequest, session: host.id, to: host.partnerKey!,
                                     authenticatedBy: hostKey)
        enrollmentKey = key
        host.step = .awaitingEnrollmentReply
        host.enrollmentExpires = expires
        host.packet = packet
        saved.host = host
        try persist()
        try prepare(packet, "Recovery setup request")
    }

    /// Selects and deletes the focused field's contents, since the device's own keyboard is hidden.
    func clearField() async throws {
        try await withBusy {
            guard mode != .practice else { notice = "Clearing simulated."; return }
            try await countdown()
            try await keyboard.clearField(maximumLength: 40)
            notice = "Field cleared. Check that it’s empty."
        }
    }

    private func receiveEnrollmentRequest(_ packet: Packet) throws {
        guard let partner = saved.partners.first(where: { $0.id == packet.session }),
              partner.receipt != nil else { throw ExchangeError.unexpected }
        let key = try exchangeKey(keyName(partner.id, "partner"))
        let request = try packet.open(EnrollmentRequest.self, as: .enrollmentRequest, session: partner.id,
                                      with: key, authenticatedBy: partner.invite.publicKey)
        guard request.expires > .now else { throw ExchangeError.expired }
        _ = try ExchangeKey.PublicKey(rawRepresentation: request.publicKey)
        enrollmentRequest = (partner.id, request)
        go(.enrollment)
        // Tests prefill a sample so nothing real is typed; the fields still work as in real use.
        account = isLocal ? "test@lockit.invalid" : ""
        password = isLocal ? "LockIt-Sample-27" : ""
    }

    func makeEnrollmentReply() throws {
        guard let (id, request) = enrollmentRequest,
              let partner = saved.partners.first(where: { $0.id == id }) else { throw ExchangeError.unexpected }
        guard request.expires > .now else { throw ExchangeError.expired }
        let address = account.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = password
        guard EnrollmentReply.validAccount(address), EnrollmentReply.validPassword(secret) else {
            notice = "Enter the Apple Account email or phone number and password."
            return
        }
        defer { account = ""; password = "" }
        let encrypted = try Packet.seal(secret, as: .enrollmentPassword, session: id, to: request.publicKey)
        let reply = EnrollmentReply(publicKey: request.publicKey, account: address, encryptedPassword: encrypted)
        let partnerKey = try exchangeKey(keyName(id, "partner"))
        let packet = try Packet.seal(reply, as: .enrollmentReply, session: id, to: partner.invite.publicKey,
                                     authenticatedBy: partnerKey)
        try prepare(packet, "Encrypted recovery setup reply")
    }

    func enterEnrollmentAccount() async throws {
        guard let host = saved.host, host.step == .awaitingEnrollmentReply,
              let reply = receivedEnrollment else { throw ExchangeError.unexpected }
        try await withBusy {
            try await typeOnDevice(reply.account)
            enrollmentAccountFilled = true
            notice = mode == .practice ? "Typing simulated." :
                "Check the address, then tap the empty password field."
        }
    }

    func enterEnrollmentPassword() async throws {
        guard var host = saved.host, host.step == .awaitingEnrollmentReply,
              let reply = receivedEnrollment else { throw ExchangeError.unexpected }
        guard let expiry = host.enrollmentExpires, expiry > .now else { throw ExchangeError.expired }
        try await withBusy {
            guard let key = enrollmentKey else { throw ExchangeError.expired }
            let secret = try reply.encryptedPassword.open(String.self, as: .enrollmentPassword, session: host.id, with: key)
            guard EnrollmentReply.validPassword(secret) else { throw ExchangeError.invalid }
            try await typeOnDevice(secret)
            host.step = .confirmEnrollment
            host.packet = nil
            host.enrollmentExpires = nil
            receivedEnrollment = nil
            enrollmentAccountFilled = false
            saved.host = host
            notice = ""
            try persist()
            enrollmentKey = nil
        }
    }

    func finishSetup() throws { try finishSetup(recoveryLinked: false) }

    func finishWithRecovery() throws { try finishSetup(recoveryLinked: true) }

    private func finishSetup(recoveryLinked: Bool) throws {
        guard var host = saved.host,
              [.offerEnrollment, .awaitingEnrollmentReply, .confirmEnrollment].contains(host.step) else {
            throw ExchangeError.unexpected
        }
        guard !recoveryLinked || host.step == .confirmEnrollment else { throw ExchangeError.unexpected }
        host.recoveryLinked = recoveryLinked
        host.step = .complete
        host.packet = nil
        host.partnerKey = nil
        host.enrollmentExpires = nil
        receivedEnrollment = nil
        enrollmentKey = nil
        saved.host = host
        try persist()
        dropSecret(keyName(host.id, "host"))
        dropSecret(keyName(host.id, "enrollment"))
        keyboard.stop()
        go(.host)
    }

    func endHost() throws {
        guard let host = saved.host else { return }
        dropSecret(keyName(host.id, "host"))
        dropSecret(keyName(host.id, "recovery"))
        dropSecret(keyName(host.id, "enrollment"))
        receivedEnrollment = nil
        enrollmentKey = nil
        pinFilled = false
        saved.host = nil
        try persist()
        keyboard.stop()
        go(.home)
    }
}
