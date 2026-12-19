import Foundation
import Observation
import ScreenTimeExchange

/// Where a setup is. Persisted, so a relaunch resumes on the same step.
enum Step: String, Codable {
    /// The invitation is out; waiting for the partner's reply.
    case invitation
    /// The PIN has arrived and is typed twice; `verifyPIN` once the repeat has been typed.
    case pinReady, verifyPIN
    /// The partner's recovery details are here and are being typed into Apple's recovery screen.
    case fillRecovery
    /// The password has been typed; waiting for the user to confirm that Apple accepted it.
    case confirmRecovery
    /// The recovery details expired, were lost when LockIt closed, or weren't sent: the request can be resent.
    case resendRecovery
    case complete
}

/// Why the recovery request has to be resent.
enum RecoveryGap: String, Codable {
    case expired, closed, notSent
}

enum DeviceKind: String, Codable {
    case iPhone, iPad

    var name: String { rawValue }
}

struct HostSetup: Codable {
    let id: UUID
    let device: String
    /// When the invitation expires.
    let expires: Date
    var deviceKind: DeviceKind
    /// Chosen before the invitation: whether to link the partner's iCloud account for recovery.
    let wantsRecovery: Bool
    var step: Step = .invitation
    /// This session's private key. Dropped when setup finishes.
    var key: Data?
    /// The attachment to share at this step: the invitation, or a resent recovery request.
    var packet: Packet?
    /// The PIN to type. Dropped once the device accepts it.
    var pin: String?
    var partnerKey: Data?
    /// When the current recovery request's one-time key stops working.
    var recoveryExpires: Date?
    /// Whether the partner's reply carried recovery details.
    var recoverySent = false
    var recoveryGap: RecoveryGap?
    var recoveryLinked = false
}

struct PartnerSetup: Codable, Identifiable {
    let id: UUID
    let device: String
    let pin: String
    let addedAt: Date
    /// This side's private key for the session. Nil for PINs moved from build 28.
    var key: Data?
    /// The setup Mac's key, to send the reply again and to check its recovery requests.
    var setupKey: Data?
    var invitationExpires: Date?
    /// Whether this partner has sent recovery details for the session.
    var recoverySent = false
}

/// A device this Mac set up, so a later edit request can name it.
struct SetUpDevice: Codable, Identifiable {
    /// The setup session, which the partner's held PIN is filed under.
    let id: UUID
    let device: String
    let deviceKind: DeviceKind
    let setUpAt: Date
    let recoveryLinked: Bool
}

struct Archive: Codable {
    var host: HostSetup?
    var partners: [PartnerSetup] = []
    var devices: [SetUpDevice] = []

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        host = try container.decodeIfPresent(HostSetup.self, forKey: .host)
        partners = try container.decodeIfPresent([PartnerSetup].self, forKey: .partners) ?? []
        // Added in build 30.
        devices = try container.decodeIfPresent([SetUpDevice].self, forKey: .devices) ?? []
    }
}

/// One approved edit of a device's Screen Time settings. Memory only: quitting abandons it.
struct EditSession {
    let requestID: UUID
    let device: String
    let setupID: UUID?
    let key: ExchangeKey
    let expires: Date
    let packet: Packet
    /// The partner's PIN, once their approval arrives. Dropped by Done Editing.
    var pin: String?
}

@MainActor
@Observable
final class Setup {
    enum Page { case home, host, reply, recovery, held, edit, approveEdit }
    enum Mode {
        case regular, practice, iPhoneTest, iPadTest
        /// Types on a real device but never submits recovery details.
        var isDeviceTest: Bool { self == .iPhoneTest || self == .iPadTest }
    }
    /// Pages shown before the invitation is created.
    enum Prep: Int, CaseIterable { case shareAcrossDevices, temporaryPasscode, appLimits, recovery, name }
    /// PIN entry pages, shown once the partner's reply has arrived.
    enum Entry: Int, CaseIterable { case connect, openPrompt, enter }
    /// Pages of an edit of Screen Time settings.
    enum EditStep: Int { case choose, request, connect, unlock, finished }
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
    private(set) var recoveryAccountFilled = false
    private(set) var pinFilled = false
    var prep = Prep.shareAcrossDevices
    var entry = Entry.connect
    var currentPasscode = ""
    var device = ""
    /// The choice on the recovery prep page.
    var wantsRecovery = true
    /// Labels only; input is identical for iPhone and iPad. Test modes still keep separate archives.
    var deviceKind = DeviceKind.iPhone
    var setupDevice: DeviceKind { saved.host?.deviceKind ?? deviceKind }
    var account = ""
    var password = ""

    // Partner side, in memory.
    /// The invitation being answered on the reply page.
    private(set) var invitation: (session: UUID, invite: Invitation)?
    /// A resent recovery request being answered on the recovery page.
    private(set) var recoveryRequest: (session: UUID, request: RecoveryRequest)?
    /// The PIN just sent in a reply, so the partner can keep a copy elsewhere.
    private(set) var repliedPIN: String?

    // Editing, in memory.
    var editStep = EditStep.choose
    /// The remembered device chosen on the edit page, or nil for another device.
    var editDeviceID: UUID?
    var editDeviceName = ""
    private(set) var edit: EditSession?
    /// An edit request the partner is answering, and the held PIN they chose for it.
    private(set) var editRequest: (session: UUID, request: EditRequest)?
    var approvingID: UUID?
    static let editLifetime: TimeInterval = 10 * 60

    // Setup side, in memory.
    /// The one-time key for the partner's recovery password. Memory only: quitting abandons it.
    private var recoveryKey: ExchangeKey?
    private var receivedRecovery: RecoveryDetails?
    static let recoveryLifetime: TimeInterval = 7 * 60
    static let invitationLifetime: TimeInterval = 48 * 60 * 60

    private let preferences: UserDefaults
    private static let developerModeKey = "LockIt.developerMode"

    /// True while recovery details sealed to the current one-time key can still be used.
    func recoveryActive(at date: Date = .now) -> Bool {
        guard recoveryKey != nil, let expiry = saved.host?.recoveryExpires else { return false }
        return expiry > date
    }
    var recoveryExpiry: Date? { saved.host?.recoveryExpires }
    var recoveryAccount: String? { receivedRecovery?.account }
    /// Why the current recovery details can't be used: they expired, or LockIt closed since.
    func recoveryLapse(at date: Date = .now) -> RecoveryGap {
        guard let expiry = saved.host?.recoveryExpires, expiry > date else { return .expired }
        return .closed
    }

    /// The partner entry for the invitation or request being answered.
    var answeringPartner: PartnerSetup? {
        guard let id = invitation?.session ?? recoveryRequest?.session else { return nil }
        return saved.partners.first { $0.id == id }
    }
    var answeringDevice: String {
        invitation?.invite.device ?? answeringPartner?.device ?? "your partner’s device"
    }
    var invitationRecovery: RecoveryRequest? { invitation?.invite.recovery }
    var recoveryRequestExpiry: Date? { recoveryRequest?.request.expires }

    /// Asks for Bluetooth permission at launch whenever macOS hasn't recorded a decision.
    func requestBluetoothAtLaunch() {
        guard mode == .regular else { return }
        keyboard.refreshAuthorization()
        if keyboard.authorization == .notDetermined { keyboard.requestAccess() }
    }

    /// The archive for this mode and side. Practice keeps everything in memory.
    private var archiveKey: String? {
        let test: String
        switch mode {
        case .regular: return "LockIt.archive.v2"
        case .practice: return nil
        case .iPhoneTest: test = "LockIt.iPhoneTest"
        case .iPadTest: test = "LockIt.iPadTest"
        }
        return "\(test).\(side == .partner ? "partner" : "setup").v2"
    }

    init(mode: Mode = .regular, side: Side = .both, preferences: UserDefaults = .standard,
         keyboard: BluetoothKeyboard = BluetoothKeyboard()) {
        self.mode = mode
        self.side = side
        self.keyboard = keyboard
        self.preferences = preferences
        var unmoved = 0
        if mode == .regular { unmoved = Self.migrateLegacyArchives(preferences) }
        developerModeEnabled = mode == .regular && preferences.bool(forKey: Self.developerModeKey)
        if let archiveKey, let data = preferences.data(forKey: archiveKey),
           let archive = try? JSONDecoder().decode(Archive.self, from: data) {
            saved = archive
        }
        if unmoved > 0 {
            notice = "\(unmoved == 1 ? "A held PIN is" : "\(unmoved) held PINs are") still in your Keychain. Quit and reopen LockIt, and allow Keychain access when asked, to move \(unmoved == 1 ? "it" : "them")."
        }
    }

    private func persist() throws {
        if let archiveKey {
            preferences.set(try JSONEncoder().encode(saved), forKey: archiveKey)
        }
    }

    // MARK: Moving held PINs from build 28

    /// Builds 28 and earlier kept held PINs in Keychain and their settings in `*.v1` archives.
    /// Each held PIN moves into the new archive, then its Keychain items are deleted. Setups
    /// still in progress are dropped. Returns how many PINs couldn't be read yet; they stay
    /// in the old archive and are retried at the next launch.
    private static func migrateLegacyArchives(_ preferences: UserDefaults) -> Int {
        preferences.removeObject(forKey: "LockIt.migratedLegacyDefaults")
        let moves: [(sources: [String], prefix: String, destination: String)] = [
            (["LockIt.setup.v1"], "", "LockIt.archive.v2"),
            (["LockIt.iPhoneTest.partner.v1", "LockIt.iPhoneTest.v1"], "test.", "LockIt.iPhoneTest.partner.v2"),
            (["LockIt.iPadTest.partner.v1", "LockIt.iPadTest.v1"], "test.", "LockIt.iPadTest.partner.v2"),
        ]
        var unmoved = 0
        for move in moves {
            for source in move.sources {
                guard let data = preferences.data(forKey: source) else { continue }
                guard var legacy = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                    preferences.removeObject(forKey: source)
                    continue
                }
                var archive = preferences.data(forKey: move.destination)
                    .flatMap { try? JSONDecoder().decode(Archive.self, from: $0) } ?? Archive()
                if let host = legacy["host"] as? [String: Any], let id = host["id"] as? String {
                    for role in ["host", "recovery", "enrollment"] { LegacyKeychain.remove("\(move.prefix)\(id).\(role)") }
                    legacy["host"] = nil
                }
                var remaining: [[String: Any]] = []
                for entry in legacy["partners"] as? [[String: Any]] ?? [] {
                    guard let idString = entry["id"] as? String, let id = UUID(uuidString: idString) else { continue }
                    let name = "\(move.prefix)\(idString)"
                    // Accepted invitations whose PIN never arrived hold nothing worth keeping.
                    guard entry["receipt"] != nil else {
                        LegacyKeychain.remove("\(name).partner")
                        continue
                    }
                    switch LegacyKeychain.read("\(name).held") {
                    case .missing:
                        LegacyKeychain.remove("\(name).partner")
                    case .unavailable:
                        remaining.append(entry)
                    case .found(let pin):
                        let device = (entry["invite"] as? [String: Any])?["device"] as? String ?? "Unnamed device"
                        let added = (entry["addedAt"] as? Double).map(Date.init(timeIntervalSinceReferenceDate:))
                            ?? LegacyKeychain.creationDate("\(name).held") ?? .now
                        if !archive.partners.contains(where: { $0.id == id }) {
                            archive.partners.append(PartnerSetup(id: id, device: device,
                                                                 pin: String(decoding: pin, as: UTF8.self),
                                                                 addedAt: added))
                        }
                        guard (try? preferences.set(JSONEncoder().encode(archive), forKey: move.destination)) != nil else {
                            remaining.append(entry)
                            continue
                        }
                        LegacyKeychain.remove("\(name).held")
                        LegacyKeychain.remove("\(name).partner")
                    }
                }
                if remaining.isEmpty {
                    preferences.removeObject(forKey: source)
                } else {
                    legacy["partners"] = remaining
                    if let data = try? JSONSerialization.data(withJSONObject: legacy) {
                        preferences.set(data, forKey: source)
                    }
                    unmoved += remaining.count
                }
            }
        }
        return unmoved
    }

    // MARK: Developer Mode and local tests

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

    // MARK: Navigation

    /// Opens an attachment from Finder in the window for the side that handles it.
    func openFromSystem(_ url: URL) throws {
        let packet = try Attachments.read(url)
        guard let test = localTest else { return try open(packet) }
        try (Self.partnerKinds.contains(packet.kind) ? test.partner : test.setup).open(packet)
    }

    /// Attachments the partner opens; the rest are opened by the setup side.
    private static let partnerKinds: Set<Kind> = [.invitation, .recoveryRequest, .editRequest]

    func go(_ page: Page) {
        self.page = page
        notice = ""
        share = nil
        fileHovered = false
        displayedPIN = nil
        displayedID = nil
        repliedPIN = nil
        account = ""
        password = ""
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

    /// Orders every page of both roles, so a change of page can slide forward or back.
    var flowPosition: Int {
        switch page {
        case .home: return 0
        case .host:
            guard let host = saved.host else { return 10 + prep.rawValue }
            switch host.step {
            case .invitation: return 20
            case .pinReady, .verifyPIN: return 30 + entry.rawValue
            case .resendRecovery: return host.packet == nil ? 40 : 41
            case .fillRecovery, .confirmRecovery: return 42
            case .complete: return 50
            }
        case .reply: return share == nil ? 60 : 61
        case .recovery: return share == nil ? 70 : 71
        case .edit: return 100 + editStep.rawValue
        case .approveEdit: return share == nil ? 110 : 111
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

    // MARK: Opening attachments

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
            go(.reply)
            invitation = (packet.session, invite)
            recoveryRequest = nil
            if let recovery = invite.recovery, recovery.expires > .now { prefillSample() }
        case .recoveryRequest:
            try receiveRecoveryRequest(packet)
        case .reply, .recoveryReply:
            try receiveHost(packet)
        case .editRequest:
            try receiveEditRequest(packet)
        case .editApproval:
            try receiveEditApproval(packet)
        case .recoveryPassword:
            throw ExchangeError.unexpected
        }
    }

    /// Tests prefill a sample so nothing real is typed; the fields still work as in real use.
    private func prefillSample() {
        guard isLocal else { return }
        account = "test@lockit.invalid"
        password = "LockIt-Sample-29"
    }

    // MARK: Setup side

    func createHost() throws {
        let label = device.trimmingCharacters(in: .whitespacesAndNewlines)
        guard saved.host == nil else { throw ExchangeError.unexpected }
        guard !label.isEmpty, label.utf8.count <= 120 else {
            notice = "Enter a name for the device."
            return
        }
        let id = UUID()
        let key = ExchangeKey()
        let expires = Date.now.addingTimeInterval(Self.invitationLifetime)
        var recovery: RecoveryRequest?
        if wantsRecovery {
            let oneTime = ExchangeKey()
            recovery = RecoveryRequest(publicKey: oneTime.publicKey.rawRepresentation,
                                       expires: .now.addingTimeInterval(Self.recoveryLifetime))
            recoveryKey = oneTime
        }
        let invite = Invitation(publicKey: key.publicKey.rawRepresentation, expires: expires,
                                device: label, recovery: recovery)
        let packet = try Packet.invitation(session: id, payload: invite)
        receivedRecovery = nil
        saved.host = HostSetup(id: id, device: label, expires: expires, deviceKind: deviceKind,
                               wantsRecovery: wantsRecovery, key: key.rawRepresentation, packet: packet,
                               recoveryExpires: recovery?.expires)
        try persist()
        try prepare(packet, "Invitation")
    }

    private func hostKey(_ host: HostSetup) throws -> ExchangeKey {
        guard let key = host.key else { throw ExchangeError.missingKey }
        return try ExchangeKey(rawRepresentation: key)
    }

    /// Recovery details that match the current one-time key, or nil if they can't be used.
    private func usableRecovery(_ details: RecoveryDetails, session: UUID) -> RecoveryDetails? {
        guard let recoveryKey, details.publicKey == recoveryKey.publicKey.rawRepresentation,
              details.password.kind == .recoveryPassword, details.password.session == session,
              RecoveryDetails.validAccount(details.account) else { return nil }
        return details
    }

    private func receiveHost(_ packet: Packet) throws {
        guard var host = saved.host, host.id == packet.session else { throw ExchangeError.wrongSession }
        guard host.step != .complete else { throw ExchangeError.alreadyHandled }
        let key = try hostKey(host)
        switch (host.step, packet.kind) {
        case (.invitation, .reply):
            guard host.expires > .now else { throw ExchangeError.expired }
            let reply = try packet.open(PartnerReply.self, as: .reply, session: host.id, with: key)
            guard reply.pin.isValid else { throw ExchangeError.invalid }
            _ = try ExchangeKey.PublicKey(rawRepresentation: reply.partnerKey)
            if let details = reply.recovery, host.wantsRecovery {
                receivedRecovery = usableRecovery(details, session: host.id)
            }
            host.pin = reply.pin.digits
            host.partnerKey = reply.partnerKey
            host.recoverySent = reply.recovery != nil
            host.packet = nil
            host.step = .pinReady
            saved.host = host
            try persist()
            entry = .connect
            go(.host)
        case (_, .reply):
            go(.host)
            throw ExchangeError.alreadyHandled
        case (.resendRecovery, .recoveryReply), (.fillRecovery, .recoveryReply):
            guard let partnerKey = host.partnerKey else { throw ExchangeError.unexpected }
            let details = try packet.open(RecoveryDetails.self, as: .recoveryReply, session: host.id,
                                          with: key, authenticatedBy: partnerKey)
            guard recoveryActive() else { throw ExchangeError.expired }
            guard let usable = usableRecovery(details, session: host.id) else { throw ExchangeError.invalid }
            receivedRecovery = usable
            recoveryAccountFilled = false
            host.step = .fillRecovery
            host.packet = nil
            saved.host = host
            try persist()
            go(.host)
        default:
            go(.host)
            throw ExchangeError.unexpected
        }
    }

    /// Shows the step's attachment again after leaving the page.
    func resumeSharing() throws {
        guard let host = saved.host, let packet = host.packet else { throw AppIssue.missing }
        try prepare(packet, packet.kind == .invitation ? "Invitation" : "Recovery request (resent)")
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

    private func pinDigits(_ host: HostSetup) throws -> String {
        guard let pin = host.pin, PIN(digits: pin).isValid else { throw ExchangeError.unexpected }
        return pin
    }

    /// Types the new PIN once, into the first new passcode prompt.
    func fillPIN() async throws {
        guard let host = saved.host, host.step == .pinReady || host.step == .verifyPIN else { throw ExchangeError.unexpected }
        try await withBusy {
            try await typeOnDevice(pinDigits(host))
            pinFilled = true
            notice = mode == .practice ? "Entry simulated." :
                "When asked to re-enter the passcode, choose Repeat PIN."
        }
    }

    /// Types the new PIN again, into the confirmation prompt.
    func repeatPIN() async throws {
        guard var host = saved.host, host.step == .pinReady || host.step == .verifyPIN else { throw ExchangeError.unexpected }
        try await withBusy {
            try await typeOnDevice(pinDigits(host))
            if host.step != .verifyPIN {
                host.step = .verifyPIN
                saved.host = host
                try persist()
            }
            notice = mode == .practice ? "Both entries simulated." :
                "Continue only if the device accepted both entries."
        }
    }

    /// The device accepted the PIN: drop this Mac's copy, then link recovery or finish.
    func verifyPIN() throws {
        guard var host = saved.host, host.step == .verifyPIN else { throw ExchangeError.unexpected }
        host.pin = nil
        pinFilled = false
        notice = ""
        guard host.wantsRecovery else {
            saved.host = host
            return try finishSetup(recoveryLinked: false)
        }
        if receivedRecovery != nil, recoveryActive() {
            host.step = .fillRecovery
        } else {
            host.step = .resendRecovery
            host.recoveryGap = host.recoverySent ? recoveryLapse() : .notSent
            host.packet = nil
            receivedRecovery = nil
        }
        recoveryAccountFilled = false
        saved.host = host
        try persist()
    }

    /// Sends the invitation's recovery request again, with a fresh one-time key.
    func resendRecoveryRequest() throws {
        guard var host = saved.host, host.wantsRecovery, let partnerKey = host.partnerKey,
              [.fillRecovery, .resendRecovery].contains(host.step) else { throw ExchangeError.unexpected }
        let oneTime = ExchangeKey()
        let expires = Date.now.addingTimeInterval(Self.recoveryLifetime)
        let request = RecoveryRequest(publicKey: oneTime.publicKey.rawRepresentation, expires: expires)
        let packet = try Packet.seal(request, as: .recoveryRequest, session: host.id, to: partnerKey,
                                     authenticatedBy: hostKey(host))
        if host.step == .fillRecovery {
            host.recoveryGap = recoveryLapse()
        }
        recoveryKey = oneTime
        receivedRecovery = nil
        recoveryAccountFilled = false
        host.step = .resendRecovery
        host.recoveryExpires = expires
        host.packet = packet
        saved.host = host
        try persist()
        go(.host)
        try prepare(packet, "Recovery request (resent)")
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

    func fillRecoveryAccount() async throws {
        guard let host = saved.host, host.step == .fillRecovery,
              let details = receivedRecovery else { throw ExchangeError.unexpected }
        try await withBusy {
            try await typeOnDevice(details.account)
            recoveryAccountFilled = true
            notice = mode == .practice ? "Typing simulated." :
                "Check the address, then tap Next on the device."
        }
    }

    func fillRecoveryPassword() async throws {
        guard var host = saved.host, host.step == .fillRecovery,
              let details = receivedRecovery else { throw ExchangeError.unexpected }
        try await withBusy {
            guard recoveryActive(), let key = recoveryKey else { throw ExchangeError.expired }
            let secret = try details.password.open(String.self, as: .recoveryPassword, session: host.id, with: key)
            guard RecoveryDetails.validPassword(secret) else { throw ExchangeError.invalid }
            try await typeOnDevice(secret)
            host.step = .confirmRecovery
            host.recoveryExpires = nil
            saved.host = host
            receivedRecovery = nil
            recoveryKey = nil
            recoveryAccountFilled = false
            notice = ""
            try persist()
        }
    }

    func finishSetup() throws { try finishSetup(recoveryLinked: false) }

    func finishWithRecovery() throws { try finishSetup(recoveryLinked: true) }

    private func finishSetup(recoveryLinked: Bool) throws {
        guard var host = saved.host,
              [.verifyPIN, .fillRecovery, .confirmRecovery, .resendRecovery].contains(host.step) else {
            throw ExchangeError.unexpected
        }
        guard !recoveryLinked || host.step == .confirmRecovery else { throw ExchangeError.unexpected }
        host.recoveryLinked = recoveryLinked
        host.step = .complete
        saved.devices.removeAll { $0.id == host.id }
        saved.devices.append(SetUpDevice(id: host.id, device: host.device, deviceKind: host.deviceKind,
                                         setUpAt: .now, recoveryLinked: recoveryLinked))
        host.key = nil
        host.pin = nil
        host.packet = nil
        host.partnerKey = nil
        host.recoveryExpires = nil
        host.recoveryGap = nil
        receivedRecovery = nil
        recoveryKey = nil
        saved.host = host
        try persist()
        keyboard.stop()
        go(.host)
    }

    func endHost() throws {
        guard saved.host != nil else { return }
        receivedRecovery = nil
        recoveryKey = nil
        pinFilled = false
        saved.host = nil
        try persist()
        keyboard.stop()
        go(.home)
    }

    // MARK: Partner side

    /// Answers the invitation: creates and saves the PIN (or reuses the one already saved),
    /// then seals it, with any recovery details, to the setup Mac.
    func makeReply() throws {
        guard let (id, invite) = invitation else { throw AppIssue.missing }
        guard invite.expires > .now else { throw ExchangeError.expired }
        let address = account.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = password
        var details: RecoveryDetails?
        // Once the recovery part has expired its fields are hidden, so anything left in them is ignored.
        if let request = invite.recovery, request.expires > .now, !address.isEmpty || !secret.isEmpty {
            guard RecoveryDetails.validAccount(address), RecoveryDetails.validPassword(secret) else {
                notice = "Enter the Apple Account email or phone number and the password, or leave both blank to skip recovery."
                return
            }
            let sealed = try Packet.seal(secret, as: .recoveryPassword, session: id, to: request.publicKey)
            details = RecoveryDetails(publicKey: request.publicKey, account: address, password: sealed)
        }
        // The PIN is saved before anything is sealed, so a reply never carries a PIN this Mac doesn't hold.
        var partner = saved.partners.first { $0.id == id }
            ?? PartnerSetup(id: id, device: invite.device, pin: PIN().digits, addedAt: .now,
                            key: ExchangeKey().rawRepresentation, setupKey: invite.publicKey,
                            invitationExpires: invite.expires)
        if partner.key == nil { partner.key = ExchangeKey().rawRepresentation }
        if details != nil { partner.recoverySent = true }
        saved.partners.removeAll { $0.id == id }
        saved.partners.append(partner)
        try persist()
        let key = try ExchangeKey(rawRepresentation: partner.key!)
        let reply = PartnerReply(pin: PIN(digits: partner.pin), partnerKey: key.publicKey.rawRepresentation,
                                 recovery: details)
        let packet = try Packet.seal(reply, as: .reply, session: id, to: invite.publicKey)
        account = ""
        password = ""
        notice = ""
        try prepare(packet, "Reply")
        repliedPIN = partner.pin
    }

    /// Whether the setup Mac can still use this PIN's reply.
    func canResendReply(_ partner: PartnerSetup) -> Bool {
        guard partner.setupKey != nil, let expires = partner.invitationExpires else { return false }
        return expires > .now
    }

    /// Prepares the same reply again from Held PINs, without recovery details.
    func resendReply(_ partner: PartnerSetup) throws {
        guard canResendReply(partner), let setupKey = partner.setupKey,
              let expires = partner.invitationExpires else { throw AppIssue.missing }
        go(.reply)
        invitation = (partner.id, Invitation(publicKey: setupKey, expires: expires,
                                             device: partner.device, recovery: nil))
        recoveryRequest = nil
        try makeReply()
    }

    private func receiveRecoveryRequest(_ packet: Packet) throws {
        guard let partner = saved.partners.first(where: { $0.id == packet.session }),
              let keyData = partner.key, let setupKey = partner.setupKey else { throw ExchangeError.wrongSession }
        let request = try packet.open(RecoveryRequest.self, as: .recoveryRequest, session: partner.id,
                                      with: ExchangeKey(rawRepresentation: keyData), authenticatedBy: setupKey)
        try request.validate()
        guard request.expires > .now else { throw ExchangeError.expired }
        go(.recovery)
        invitation = nil
        recoveryRequest = (partner.id, request)
        prefillSample()
    }

    func makeRecoveryReply() throws {
        guard let (id, request) = recoveryRequest,
              let index = saved.partners.firstIndex(where: { $0.id == id }),
              let keyData = saved.partners[index].key,
              let setupKey = saved.partners[index].setupKey else { throw ExchangeError.unexpected }
        guard request.expires > .now else { throw ExchangeError.expired }
        let address = account.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = password
        guard RecoveryDetails.validAccount(address), RecoveryDetails.validPassword(secret) else {
            notice = "Enter the Apple Account email or phone number and the password."
            return
        }
        let sealed = try Packet.seal(secret, as: .recoveryPassword, session: id, to: request.publicKey)
        let details = RecoveryDetails(publicKey: request.publicKey, account: address, password: sealed)
        let packet = try Packet.seal(details, as: .recoveryReply, session: id, to: setupKey,
                                     authenticatedBy: ExchangeKey(rawRepresentation: keyData))
        saved.partners[index].recoverySent = true
        try persist()
        account = ""
        password = ""
        notice = ""
        try prepare(packet, "Recovery reply")
    }

    func showPIN(_ partner: PartnerSetup) {
        if displayedID == partner.id { displayedID = nil; displayedPIN = nil; return }
        displayedPIN = partner.pin
        displayedID = partner.id
    }

    func removeHeld(_ partner: PartnerSetup) throws {
        saved.partners.removeAll { $0.id == partner.id }
        displayedPIN = nil
        displayedID = nil
        try persist()
    }

    // MARK: Editing Screen Time settings

    func beginEdit() {
        endEdit()
        editStep = .choose
        editDeviceID = saved.devices.last?.id
        editDeviceName = ""
        go(.edit)
    }

    /// The device the edit page has chosen: a remembered one, or the typed name.
    private var editTarget: (name: String, setup: UUID?) {
        if let id = editDeviceID, let device = saved.devices.first(where: { $0.id == id }) {
            return (device.device, device.id)
        }
        return (editDeviceName.trimmingCharacters(in: .whitespacesAndNewlines), nil)
    }

    /// Creates the request, with a fresh one-time key for the partner's approval.
    func createEditRequest() throws {
        let target = edit.map { ($0.device, $0.setupID) } ?? editTarget
        guard !target.0.isEmpty, target.0.utf8.count <= 120 else {
            notice = "Enter the device’s name."
            return
        }
        let key = ExchangeKey()
        let expires = Date.now.addingTimeInterval(Self.editLifetime)
        let request = EditRequest(publicKey: key.publicKey.rawRepresentation, expires: expires,
                                  device: target.0, setup: target.1)
        let requestID = UUID()
        let packet = try Packet.editRequest(session: requestID, payload: request)
        edit = EditSession(requestID: requestID, device: target.0, setupID: target.1, key: key,
                           expires: expires, packet: packet)
        go(.edit)
        editStep = .request
        try prepare(packet, "Edit request")
    }

    /// True while the partner's approval can still be accepted.
    func editRequestActive(at date: Date = .now) -> Bool {
        guard let edit else { return false }
        return edit.expires > date
    }

    /// Shows the edit request again after leaving the page.
    func resumeEditSharing() throws {
        guard let edit else { throw AppIssue.missing }
        try prepare(edit.packet, "Edit request")
    }

    private func receiveEditApproval(_ packet: Packet) throws {
        guard var session = edit, session.requestID == packet.session else {
            throw AppIssue.editEnded
        }
        guard session.pin == nil else { throw ExchangeError.alreadyHandled }
        guard session.expires > .now else { throw ExchangeError.expired }
        let approval = try packet.open(EditApproval.self, as: .editApproval, session: session.requestID,
                                       with: session.key)
        guard approval.pin.isValid else { throw ExchangeError.invalid }
        // A device named by hand is remembered once its approval arrives, so later edits can pick it.
        if session.setupID == nil, let id = approval.setup, !saved.devices.contains(where: { $0.id == id }) {
            saved.devices.append(SetUpDevice(id: id, device: session.device, deviceKind: .iPhone,
                                             setUpAt: .now, recoveryLinked: false))
            try persist()
        }
        session.pin = approval.pin.digits
        edit = session
        go(.edit)
        editStep = .connect
    }

    /// Types the approved PIN into the device's passcode prompt. Available until Done Editing,
    /// since moving between Screen Time menus can ask for it more than once.
    func typeEditPIN() async throws {
        guard editStep == .unlock, let pin = edit?.pin else { throw ExchangeError.unexpected }
        try await withBusy {
            try await typeOnDevice(pin)
            notice = mode == .practice ? "Entry simulated." :
                "If the device asks for the passcode again, choose Type PIN again."
        }
    }

    /// Done Editing: the PIN and key leave this Mac's memory.
    func finishEdit() {
        edit = nil
        keyboard.stop()
        go(.edit)
        editStep = .finished
    }

    /// Cancels or closes an edit, dropping anything it held.
    func endEdit() {
        if edit != nil { keyboard.stop() }
        edit = nil
    }

    func forgetDevice(_ device: SetUpDevice) throws {
        saved.devices.removeAll { $0.id == device.id }
        if editDeviceID == device.id { editDeviceID = saved.devices.last?.id }
        try persist()
    }

    // Partner side.

    private func receiveEditRequest(_ packet: Packet) throws {
        let request = try packet.editRequest()
        go(.approveEdit)
        editRequest = (packet.session, request)
        let sameName = saved.partners.filter {
            $0.device.localizedCaseInsensitiveCompare(request.device) == .orderedSame
        }
        approvingID = saved.partners.first(where: { $0.id == request.setup })?.id
            ?? (sameName.count == 1 ? sameName[0].id : nil)
    }

    /// Seals the chosen held PIN to the request's one-time key.
    func approveEdit() throws {
        guard let (session, request) = editRequest else { throw AppIssue.missing }
        guard request.expires > .now else { throw ExchangeError.expired }
        guard let id = approvingID, let partner = saved.partners.first(where: { $0.id == id }) else {
            notice = "Choose which PIN to send."
            return
        }
        let packet = try Packet.seal(EditApproval(pin: PIN(digits: partner.pin), setup: partner.id), as: .editApproval,
                                     session: session, to: request.publicKey)
        notice = ""
        try prepare(packet, "Edit approval")
    }
}
