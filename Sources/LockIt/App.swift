import SwiftUI
import Sparkle
import UniformTypeIdentifiers
import ScreenTimeExchange

@MainActor
private final class WindowLifecycle: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

/// Shows the Developer Mode item only when the LockIt menu is opened with Option held.
/// SwiftUI always creates the item and refreshes it as the menu opens, so a proxy delegate
/// forwards to SwiftUI's delegate and then hides or shows the item just before the menu draws.
@MainActor
private final class DeveloperMenuReveal: NSObject, NSMenuDelegate {
    static let title = "Developer Mode"
    private weak var original: NSMenuDelegate?
    private var observer: Any?

    override init() {
        super.init()
        // queue: nil delivers synchronously on the main thread, before the menu opens.
        observer = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification,
                                                          object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.install() }
        }
    }

    private var appMenu: NSMenu? { NSApp.mainMenu?.items.first?.submenu }

    private func install() {
        guard let menu = appMenu else { return }
        if menu.delegate !== self {
            original = menu.delegate
            menu.delegate = self
        }
        apply(to: menu)
    }

    private func apply(to menu: NSMenu) {
        guard menu === appMenu else { return }
        // The click that opened the menu carries its modifiers; the live state covers keyboard navigation.
        let flags = NSEvent.modifierFlags.union(NSApp.currentEvent?.modifierFlags ?? [])
        let reveal = flags.contains(.option)
        for item in menu.items where item.title == Self.title { item.isHidden = !reveal }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        original?.menuNeedsUpdate?(menu)
        apply(to: menu)
    }

    func menuWillOpen(_ menu: NSMenu) {
        original?.menuWillOpen?(menu)
        apply(to: menu)
    }

    func menuDidClose(_ menu: NSMenu) {
        original?.menuDidClose?(menu)
    }

    // Forward every other delegate call to SwiftUI's delegate.
    override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || (original?.responds(to: selector) ?? false)
    }

    override func forwardingTarget(for selector: Selector!) -> Any? {
        original?.responds(to: selector) == true ? original : nil
    }
}

@main
struct LockItApp: App {
    static let partnerWindow = "partner"
    @NSApplicationDelegateAdaptor(WindowLifecycle.self) private var lifecycle
    private let setup = Setup()
    private let developerMenu = DeveloperMenuReveal()
    private let updater = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)

    var body: some Scene {
        let developerModeEnabled = setup.developerModeEnabled
        let testActive = setup.localTest != nil
        let testBusy = setup.localTest?.busy == true

        Window("LockIt", id: "main") {
            Group {
                if let test = setup.localTest {
                    PartnerWindow(setup: test.setup, exitTest: setup.exitTest)
                } else {
                    PartnerWindow(setup: setup)
                }
            }
            .onAppear { setup.requestBluetoothAtLaunch() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                setup.keyboard.refreshAuthorization()
            }
            .onOpenURL { url in
                Task {
                    do { try setup.openFromSystem(url) }
                    catch { (setup.localTest?.setup ?? setup).report(error) }
                }
            }
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)

        // A local test's partner side, so attachments travel between two windows as between two Macs.
        Window("Partner Mac", id: Self.partnerWindow) {
            Group {
                if let test = setup.localTest {
                    PartnerWindow(setup: test.partner, exitTest: setup.exitTest)
                } else {
                    Text("Start a local test to use this window.")
                        .foregroundStyle(.secondary)
                        .padding(40)
                }
            }
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .defaultPosition(.trailing)
        .restorationBehavior(.disabled)
        .commands {
            CommandGroup(replacing: .newItem) { }
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { updater.checkForUpdates(nil) }

                Button("Request Bluetooth Access…") { setup.keyboard.requestAccess() }

                Toggle(DeveloperMenuReveal.title, isOn: Binding(
                    get: { setup.developerModeEnabled },
                    set: { setup.setDeveloperMode($0) }
                ))
                .disabled(testBusy)

                if developerModeEnabled {
                    Button("Test Locally…") { setup.selectingTest = true }
                        .disabled(testActive || setup.busy)
                }
            }
        }
    }
}

private struct PartnerWindow: View {
    @Bindable var setup: Setup
    var exitTest: (() -> Void)?
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    /// Setup pages share a minimum height so the window doesn't jump between steps.
    private static let flowHeight: CGFloat = 250

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            topBar
            let position = setup.flowPosition
            let forward = setup.isMovingForward(to: position)
            ZStack(alignment: .topLeading) {
                Group {
                    switch setup.page {
                    case .home: home
                    case .host: host
                    case .reply: reply
                    case .recovery: recovery
                    case .held: held
                    case .edit: edit
                    case .approveEdit: approveEdit
                    }
                }
                .id(position)
                // The next page drifts in from the right and fades up; going back, from the left.
                .transition(.asymmetric(
                    insertion: .offset(x: forward ? 24 : -24).combined(with: .opacity),
                    removal: .opacity.animation(.easeOut(duration: 0.1))
                ))
            }
            .animation(.easeOut(duration: 0.25), value: position)
            .disabled(setup.busy)
        }
        .padding(.horizontal, 24)
        .padding(.top, 32)
        .padding(.bottom, 20)
        .frame(width: 420, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .fileImporter(isPresented: $setup.importing, allowedContentTypes: [.lockItShare, .json]) { result in
            run { try setup.open(result.get()) }
        }
        .modifier(Dialogs(setup: setup))
        .onDrop(of: [.lockItShare, .json, .fileURL], isTargeted: $setup.dropTargeted) { providers in
            guard let first = providers.first, !setup.busy else { return false }
            // NSItemProvider is thread-safe; its loading runs off the main actor.
            nonisolated(unsafe) let provider = first
            Task {
                do { try setup.open(await Attachments.packet(from: provider)) }
                catch { setup.report(error) }
            }
            return true
        }
        .overlay {
            if setup.dropTargeted {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.accentColor, lineWidth: 3)
                    .padding(4)
                    .allowsHitTesting(false)
            }
        }
        .onAppear { if setup.side == .setup { openWindow(id: LockItApp.partnerWindow) } }
        .onDisappear { if setup.side == .setup { dismissWindow(id: LockItApp.partnerWindow) } }
    }

    @ViewBuilder private var topBar: some View {
        if let exitTest {
            HStack {
                Button("Exit Test", action: exitTest)
                if setup.side == .setup {
                    Button("Show Partner Mac") { openWindow(id: LockItApp.partnerWindow) }
                }
                Spacer()
                Text("\(setup.mode == .practice ? "Practice" : "\(setup.setupDevice.name) Test") · \(setup.side == .partner ? "Partner Mac" : "Setup Mac")")
            }
            .buttonStyle(.plain)
            .font(.callout)
            .foregroundStyle(.secondary)
            .disabled(setup.busy)
        }
        if setup.page != .home {
            Button { setup.go(.home) } label: {
                Label("Home", systemImage: "chevron.left")
            }
            .buttonStyle(.plain)
            .font(.callout)
            .foregroundStyle(.secondary)
            .disabled(setup.busy)
        }
    }

    /// The prepared attachment as a file you can pick up, with its one instruction beside it:
    /// drag it into a conversation (or, in a test, onto the other window), or use Share.
    @ViewBuilder private func shareFile(_ instruction: String) -> some View {
        if let file = setup.share {
            HStack(spacing: 14) {
                fileTile(file)
                VStack(alignment: .leading, spacing: 8) {
                    Text(instruction)
                        .fixedSize(horizontal: false, vertical: true)
                    ShareLink(item: file) {
                        Label("Share…", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(.borderedProminent)
                }
                Spacer(minLength: 0)
            }
        }
    }

    private static let tileSize = CGSize(width: 116, height: 92)

    /// A Finder-style document: open-hand cursor, lifts on hover, and drags as the file itself.
    private func fileTile(_ file: URL) -> some View {
        let name = file.deletingPathExtension().lastPathComponent
        let icon = NSWorkspace.shared.icon(forFile: file.path)
        let lifted = setup.fileHovered
        return VStack(spacing: 4) {
            Image(nsImage: icon)
                .resizable()
                .frame(width: 48, height: 48)
            Text(name)
                .font(.caption)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .truncationMode(.middle)
        }
        .padding(8)
        .frame(width: Self.tileSize.width, height: Self.tileSize.height)
        .background(.background, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary))
        .shadow(color: .black.opacity(lifted ? 0.22 : 0.08), radius: lifted ? 7 : 2, y: lifted ? 4 : 1)
        .scaleEffect(lifted ? 1.04 : 1)
        .animation(.easeOut(duration: 0.15), value: lifted)
        .onHover { setup.fileHovered = $0 }
        .pointerStyle(.grabIdle)
        .onDrag {
            NSItemProvider(contentsOf: file) ?? NSItemProvider()
        } preview: {
            HStack(spacing: 8) {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 40, height: 40)
                Text(name).font(.callout)
            }
            .padding(8)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(name) file")
        .accessibilityHint("Drag into a conversation to send it.")
    }

    /// Where an expected attachment goes: an empty slot the shape of a file tile.
    /// A drop anywhere on the window counts; Choose File… is the alternative.
    private func dropZone(_ prompt: String) -> some View {
        let targeted = setup.dropTargeted
        let tint = targeted ? Color.accentColor : Color.secondary
        return HStack(spacing: 14) {
            Image(nsImage: NSWorkspace.shared.icon(for: .lockItShare))
                .resizable()
                .frame(width: 48, height: 48)
                .opacity(targeted ? 0.8 : 0.3)
                .saturation(targeted ? 1 : 0)
                .frame(width: Self.tileSize.width, height: Self.tileSize.height)
                .background {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(targeted ? Color.accentColor.opacity(0.08) : .clear)
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(tint.opacity(targeted ? 1 : 0.5),
                                      style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                }
                .animation(.easeOut(duration: 0.15), value: targeted)
            VStack(alignment: .leading, spacing: 8) {
                Text(prompt)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Choose File…") { setup.importing = true }
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private var notice: some View {
        if !setup.notice.isEmpty {
            Text(setup.notice)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.updatesFrequently)
        }
    }
}

private struct Dialogs: ViewModifier {
    @Bindable var setup: Setup

    func body(content: Content) -> some View {
        content
        .confirmationDialog("Test on this Mac", isPresented: $setup.selectingTest, titleVisibility: .visible) {
            Button("Practice Without a Device") { run { try setup.startTest(.practice) } }
            Button("Test With My iPhone") { run { try setup.startTest(.iPhoneTest) } }
            Button("Test With My iPad") { run { try setup.startTest(.iPadTest) } }
        } message: {
            Text("Attachments stay on this Mac. Practice simulates entry. Testing with a device sets a real Screen Time PIN and saves it under Test PINs.")
        }
        .confirmationDialog("End this setup?", isPresented: $setup.ending, titleVisibility: .visible) {
            Button("End Setup", role: .destructive) { run(setup.endHost) }
        } message: {
            Text("Any PIN already set stays on the device. Your partner can still retrieve their saved copy.")
        }
        .confirmationDialog("Remove this saved PIN?", isPresented: Binding(
            get: { setup.removing != nil }, set: { if !$0 { setup.removing = nil } }
        ), titleVisibility: .visible, presenting: setup.removing) { partner in
            Button("Remove PIN", role: .destructive) { run { try setup.removeHeld(partner) } }
        } message: { partner in
            Text("Make sure \(partner.device) has a new PIN or another way to recover it.")
        }
    }

    private func run(_ action: () throws -> Void) {
        do { try action() }
        catch { setup.report(error) }
    }
}

extension PartnerWindow {

    // MARK: Home

    private var home: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                heading("LockIt")
                Text("Lock Screen Time with a PIN your partner holds.")
                    .foregroundStyle(.secondary)
            }
            if setup.side != .partner {
                Group {
                    if let host = setup.saved.host {
                        Button("Resume \(host.device) Setup") { setup.beginHost() }
                    } else {
                        Button("Set Up an iPhone or iPad") { setup.beginHost() }
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                Button("Edit Screen Time Settings") { setup.beginEdit() }
            }
            if setup.side != .partner, setup.mode != .practice, !setup.keyboard.hasAccess {
                HStack(spacing: 4) {
                    Text("LockIt needs Bluetooth access.")
                        .foregroundStyle(.secondary)
                    Button("Allow Bluetooth…") { setup.keyboard.requestAccess() }
                        .buttonStyle(.link)
                }
                .font(.callout)
            }
            if setup.side != .partner { Divider() }
            dropZone("Drag a LockIt attachment here to open it.")
            if setup.side != .setup {
                Button(setup.isLocal ? "Test PINs" : "Held PINs") { setup.go(.held) }
            }
            notice
        }
    }

    // MARK: Setup flow

    @ViewBuilder private var host: some View {
        if let host = setup.saved.host {
            hostStep(host)
                .task(id: host.step) {
                    if setup.mode != .practice, Self.typingSteps.contains(host.step) { setup.keyboard.start() }
                }
        } else {
            prepStep
        }
    }

    private static let typingSteps: Set<Step> = [
        .pinReady, .verifyPIN, .fillRecovery, .confirmRecovery, .resendRecovery,
    ]

    private static let recoveryMinutes = Int(Setup.recoveryLifetime / 60)

    @ViewBuilder private var prepStep: some View {
        switch setup.prep {
        case .shareAcrossDevices:
            page("Turn off Share Across Devices") {
                path("Settings", "Screen Time", "Share Across Devices")
                Text("Turn it off so your other devices can’t change these limits.")
            } leading: {
                EmptyView()
            } trailing: {
                continueButton { setup.prep = .temporaryPasscode }
            }
        case .temporaryPasscode:
            page("Set a temporary passcode") {
                path("Settings", "Screen Time", "Lock Screen Time Settings")
                steps("Enter **1234** twice.",
                      "If asked for a recovery Apple Account, swipe down to dismiss it for now.")
                secondary("Skip this if the device already has a passcode.")
            } leading: {
                EmptyView()
            } trailing: {
                backButton { setup.prep = .shareAcrossDevices }
                continueButton { setup.prep = .appLimits }
            }
        case .appLimits:
            page("Set your app limits") {
                path("Settings", "Screen Time", "App Limits")
                steps("Turn on **App Limits**, then tap **Add Limit**.",
                      "Choose apps, tap **Next**, and set a time.",
                      "Turn on **Block at End of Limit**, then tap **Add**.")
            } leading: {
                EmptyView()
            } trailing: {
                backButton { setup.prep = .temporaryPasscode }
                continueButton { setup.prep = .recovery }
            }
        case .recovery:
            page("Choose recovery") {
                Text("A recovery Apple Account can reset the passcode if it’s forgotten.")
                Picker("Recovery", selection: $setup.wantsRecovery) {
                    Text("Link your partner’s iCloud (hardest to bypass)").tag(true)
                    Text("Skip recovery").tag(false)
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
                if setup.wantsRecovery {
                    secondary("Your partner adds their iCloud details when they reply. They have \(Self.recoveryMinutes) minutes from when you create the invitation, so check they’re available now and keep LockIt open.")
                } else {
                    secondary("Without a recovery account, the lock can be bypassed with the device’s own iCloud account.")
                }
            } leading: {
                EmptyView()
            } trailing: {
                backButton { setup.prep = .appLimits }
                continueButton { setup.prep = .name }
            }
        case .name:
            page("Name this device") {
                TextField("Name", text: $setup.device, prompt: Text("e.g. Sam’s iPhone"))
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                    .onSubmit { run(setup.createHost) }
                secondary("Your partner sees this name.")
            } leading: {
                EmptyView()
            } trailing: {
                backButton { setup.prep = .recovery }
                Button("Create Invitation") { run(setup.createHost) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(setup.device.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    @ViewBuilder private func hostStep(_ host: HostSetup) -> some View {
        switch host.step {
        case .invitation:
            page("Send the invitation") {
                shareOrOpen("Show Invitation", send: "Send this invitation to your partner.",
                            expecting: "your partner’s reply")
                if host.wantsRecovery { invitationRecoveryStatus }
            } leading: {
                endSetupButton
            } trailing: {
                EmptyView()
            }
        case .pinReady, .verifyPIN:
            entryStep(host)
        case .resendRecovery:
            resendRecoveryPage(host)
        case .fillRecovery, .confirmRecovery:
            fillRecoveryPage(host)
        case .complete:
            page(setup.mode.isDeviceTest ? "Test complete" : "Setup complete") {
                Text(setup.mode.isDeviceTest ? "The test PIN is saved under Test PINs in the Partner Mac window." :
                     "Your partner holds the PIN and can share it when you need it.")
            } leading: {
                EmptyView()
            } trailing: {
                Button("Done") { run(setup.endHost) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    /// How long the partner has to add recovery details to their reply.
    private var invitationRecoveryStatus: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            if setup.recoveryActive(at: context.date), let expiry = setup.recoveryExpiry {
                secondary("Your partner has until \(expiry.formatted(date: .omitted, time: .shortened)) to add their recovery details. Keep LockIt open until their reply arrives.")
            } else if setup.recoveryLapse(at: context.date) == .closed {
                secondary("LockIt was closed, so recovery details in your partner’s reply can’t be used. Once the PIN is set, you can resend the recovery request.")
            } else {
                secondary("The time to add recovery details has passed. Your partner can still send the PIN, and you can resend the recovery request once it’s set.")
            }
        }
    }

    @ViewBuilder private func resendRecoveryPage(_ host: HostSetup) -> some View {
        page(host.packet == nil ? "Resend the recovery request" : "Recovery request resent") {
            Text("Keep Apple’s recovery screen open on the device.")
            TimelineView(.periodic(from: .now, by: 1)) { context in
                if host.packet == nil {
                    Text(resendReason(host.recoveryGap))
                        .fixedSize(horizontal: false, vertical: true)
                } else if setup.recoveryActive(at: context.date), let expiry = setup.recoveryExpiry {
                    VStack(alignment: .leading, spacing: 12) {
                        secondary("Your partner has until \(expiry.formatted(date: .omitted, time: .shortened)) to reply.")
                        shareOrOpen("Show Recovery Request", send: "Send this request to your partner.",
                                    expecting: "your partner’s recovery reply")
                    }
                } else {
                    Text(setup.recoveryLapse(at: context.date) == .closed ?
                         "LockIt was closed, so this request can no longer be used. Resend it to try again." :
                         "This request expired before your partner’s reply was used. Resend it to try again.")
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } leading: {
            finishWithoutRecoveryButton
        } trailing: {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                if host.packet == nil || !setup.recoveryActive(at: context.date) {
                    Button("Resend Request") { run(setup.resendRecoveryRequest) }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
    }

    private func resendReason(_ gap: RecoveryGap?) -> String {
        switch gap {
        case .notSent?:
            "Your partner sent the PIN without recovery details. Resend the recovery request to ask again."
        case .closed?:
            "LockIt was closed, so your partner’s recovery details can no longer be used. Resend the recovery request and ask them to enter the details again."
        case .expired?, nil:
            "The recovery details expired before they were filled. Resend the recovery request to your partner and ask them to enter the details again."
        }
    }

    @ViewBuilder private func fillRecoveryPage(_ host: HostSetup) -> some View {
        let confirming = host.step == .confirmRecovery
        let deviceTest = setup.mode.isDeviceTest
        page("Link your partner’s recovery account") {
            Text("Apple is now asking for a recovery account on the device. Leave that screen open.")
            steps("Tap the **Apple Account** field, then choose **Fill Email**.",
                  "Tap **Next** on the device.",
                  "When the password field appears, choose **Fill Password**.",
                  deviceTest ? "Clear the sample password with **Clear Field** without submitting it, then choose **Finish Test**." :
                    "Tap **Next**, then choose **Apple Accepted Recovery** once Apple accepts the account.")
            if confirming {
                actions { Button("Clear Field") { runAsync(setup.clearField) } }
            } else {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    if setup.recoveryActive(at: context.date), setup.recoveryAccount != nil,
                       let expiry = setup.recoveryExpiry {
                        VStack(alignment: .leading, spacing: 12) {
                            if let account = setup.recoveryAccount {
                                LabeledContent("Account") { Text(account).textSelection(.enabled) }
                            }
                            secondary("These details can be filled until \(expiry.formatted(date: .omitted, time: .shortened)).")
                            actions {
                                Button("Fill Email") { runAsync(setup.fillRecoveryAccount) }
                                Button("Fill Password") { runAsync(setup.fillRecoveryPassword) }
                                    .disabled(!setup.recoveryAccountFilled)
                                Button("Clear Field") { runAsync(setup.clearField) }
                            }
                        }
                    } else {
                        HStack(spacing: 10) {
                            statusLine(setup.recoveryLapse(at: context.date) == .closed ?
                                       "LockIt was closed, so these details can no longer be used." :
                                       "These recovery details expired.", color: .orange)
                            Button("Resend Request") { run(setup.resendRecoveryRequest) }
                        }
                    }
                }
            }
            keyboardStatus
        } leading: {
            finishWithoutRecoveryButton
        } trailing: {
            Button(deviceTest ? "Finish Test" : "Apple Accepted Recovery") {
                run(deviceTest ? setup.finishSetup : setup.finishWithRecovery)
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(!confirming)
        }
    }

    @ViewBuilder private func entryStep(_ host: HostSetup) -> some View {
        let practice = setup.mode == .practice
        switch setup.entry {
        case .connect:
            page("Connect as a keyboard") {
                path("Settings", "Bluetooth")
                steps("Under **Other Devices**, tap **\(BluetoothKeyboard.advertisedName)** or **\(BluetoothKeyboard.macName)**.",
                      "Tap **Pair** if asked.")
                keyboardStatus
            } leading: {
                endSetupButton
            } trailing: {
                continueButton { setup.entry = .openPrompt }
                    .disabled(!practice && !setup.keyboard.isConnected)
            }
        case .openPrompt:
            page("Open the passcode prompt") {
                path("Settings", "Screen Time", "Change Screen Time Passcode")
                VStack(alignment: .leading, spacing: 7) {
                    steps(from: 1, "Choose **Change Screen Time Passcode**.",
                          "Enter the current passcode here, then choose **Type It**.")
                    HStack {
                        SecureField("Current passcode", text: $setup.currentPasscode)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { runAsync(setup.typeCurrentPasscode) }
                        Button("Type It") { runAsync(setup.typeCurrentPasscode) }
                            .disabled(setup.currentPasscode.isEmpty)
                    }
                    .padding(.leading, Self.stepIndent)
                    .padding(.vertical, 2)
                    steps(from: 3, "Stop at **Enter New Passcode**.")
                }
                keyboardStatus
            } leading: {
                endSetupButton
            } trailing: {
                backButton { setup.entry = .connect }
                continueButton { setup.entry = .enter }
            }
        case .enter:
            let repeatable = setup.pinFilled || host.step == .verifyPIN
            page("Enter the new PIN") {
                Text("Look away from the device while LockIt types.")
                steps("Choose **Fill PIN**.",
                      "When asked to re-enter it, choose **Repeat PIN**.",
                      host.wantsRecovery ?
                        "If Apple asks for a recovery Apple Account, leave that screen open and choose **PIN Accepted**." :
                        "If Apple asks for a recovery Apple Account, swipe down to dismiss it, then choose **PIN Accepted**.")
                actions {
                    Button("Fill PIN") { runAsync(setup.fillPIN) }
                    Button("Repeat PIN") { runAsync(setup.repeatPIN) }
                        .disabled(!repeatable)
                }
                keyboardStatus
            } leading: {
                endSetupButton
            } trailing: {
                backButton { setup.entry = .openPrompt }
                Button("PIN Accepted") { run(setup.verifyPIN) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(host.step != .verifyPIN)
            }
        }
    }

    // MARK: Editing Screen Time settings

    @ViewBuilder private var edit: some View {
        Group {
            switch setup.editStep {
            case .choose: editChoose
            case .request: editRequestPage
            case .connect: editConnect
            case .unlock: editUnlock
            case .finished: editFinished
            }
        }
        .task(id: setup.editStep) {
            if setup.mode != .practice, [.connect, .unlock].contains(setup.editStep) { setup.keyboard.start() }
        }
    }

    private var editChoose: some View {
        let devices = setup.saved.devices
        let ready = setup.editDeviceID != nil || !setup.editDeviceName.trimmingCharacters(in: .whitespaces).isEmpty
        return page("Edit Screen Time settings") {
            Text("Your partner approves each edit by sending the PIN back. LockIt types it into the device; you won’t see it.")
                .fixedSize(horizontal: false, vertical: true)
            Picker("Device", selection: $setup.editDeviceID) {
                ForEach(devices) { device in
                    Text(device.device).tag(Optional(device.id))
                }
                Text("Another device").tag(UUID?.none)
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            if setup.editDeviceID == nil {
                TextField("Name", text: $setup.editDeviceName, prompt: Text("The name your partner knows it by"))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { run(setup.createEditRequest) }
                secondary("Your partner chooses which of their held PINs to send.")
            }
        } leading: {
            if let id = setup.editDeviceID, let device = devices.first(where: { $0.id == id }) {
                Button("Forget \(device.device)") { run { try setup.forgetDevice(device) } }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
        } trailing: {
            Button("Create Request") { run(setup.createEditRequest) }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!ready)
        }
    }

    private var editRequestPage: some View {
        page("Send the edit request") {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                if setup.editRequestActive(at: context.date), let expiry = setup.edit?.expires {
                    VStack(alignment: .leading, spacing: 12) {
                        secondary("Your partner has until \(expiry.formatted(date: .omitted, time: .shortened)) to approve.")
                        if setup.share == nil {
                            actions { Button("Show Edit Request") { run(setup.resumeEditSharing) } }
                        }
                        shareFile("Send this request to your partner.")
                        dropZone("Drag your partner’s approval here.")
                    }
                } else {
                    HStack(spacing: 10) {
                        statusLine("This request expired before your partner approved it.", color: .orange)
                        Button("Request Again") { run(setup.createEditRequest) }
                    }
                }
            }
        } leading: {
            cancelEditButton
        } trailing: {
            EmptyView()
        }
    }

    private var editConnect: some View {
        page("Connect as a keyboard") {
            path("Settings", "Bluetooth")
            steps("Under **Other Devices**, tap **\(BluetoothKeyboard.advertisedName)** or **\(BluetoothKeyboard.macName)**.",
                  "Tap **Pair** if asked.")
            keyboardStatus
        } leading: {
            cancelEditButton
        } trailing: {
            continueButton { setup.editStep = .unlock }
                .disabled(setup.mode != .practice && !setup.keyboard.isConnected)
        }
    }

    private var editUnlock: some View {
        page("Unlock Screen Time") {
            path("Settings", "Screen Time", "App Limits")
            steps("Tap the limit you want to change, or **Add Limit**.",
                  "When the device asks for the Screen Time passcode, look away and choose **Type PIN**.",
                  "Make your changes. If another menu asks for the passcode, choose **Type PIN** again.",
                  "When you’re finished, choose **Done Editing** to clear the PIN from this Mac.")
            actions {
                Button("Type PIN") { runAsync(setup.typeEditPIN) }
                Button("Clear Field") { runAsync(setup.clearField) }
            }
            keyboardStatus
        } leading: {
            EmptyView()
        } trailing: {
            Button("Done Editing") { setup.finishEdit() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
        }
    }

    private var editFinished: some View {
        page("Editing finished") {
            Text("The PIN is cleared from this Mac. Your partner still holds it.")
        } leading: {
            EmptyView()
        } trailing: {
            Button("Done") { setup.go(.home) }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
        }
    }

    private var cancelEditButton: some View {
        Button("Cancel Edit") { setup.endEdit(); setup.go(.home) }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
    }

    // MARK: Keyboard status

    @ViewBuilder private var keyboardStatus: some View {
        if setup.mode == .practice {
            statusLine("Practice simulates the keyboard.", color: .secondary)
        } else {
            let keyboard = setup.keyboard
            HStack(spacing: 8) {
                switch keyboard.state {
                case .connected:
                    statusLine("Keyboard connected", color: .green)
                case .multiple:
                    statusLine("Disconnect the other device.", color: .orange)
                case .waiting:
                    statusLine("Waiting for the device…", color: .orange)
                case .idle, .starting:
                    statusLine("Starting Bluetooth…", color: .secondary)
                case .off:
                    statusLine("Turn on Bluetooth on this Mac.", color: .red)
                case .unauthorized:
                    statusLine("Bluetooth access is off.", color: .red)
                    Button("Allow…") { keyboard.requestAccess() }
                        .buttonStyle(.link)
                case .unsupported:
                    statusLine("This Mac can’t act as a keyboard.", color: .red)
                case .failed:
                    statusLine("Bluetooth couldn’t start.", color: .red)
                    Button("Retry") { keyboard.stop(); keyboard.start() }
                        .buttonStyle(.link)
                }
            }
            .font(.callout)
        }
    }

    private func statusLine(_ text: String, color: Color) -> some View {
        HStack(spacing: 7) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text).foregroundStyle(.secondary)
        }
        .font(.callout)
    }

    // MARK: Page building blocks

    /// Title, body, notice, then a footer with secondary actions leading and navigation trailing.
    private func page<Content: View, Leading: View, Trailing: View>(
        _ title: String,
        minHeight: CGFloat = flowHeight,
        @ViewBuilder content: () -> Content,
        @ViewBuilder leading: () -> Leading,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            heading(title)
                .padding(.bottom, 14)
            VStack(alignment: .leading, spacing: 14) {
                content()
                notice
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 20)
            HStack(spacing: 8) {
                HStack(spacing: 18) { leading() }
                Spacer()
                trailing()
            }
        }
        .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .topLeading)
    }

    /// A row of inline actions that act on the device.
    private func actions<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 8) { content() }
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// A settings location on the device, such as Settings › Screen Time.
    private func path(_ raw: String...) -> some View {
        // Keep each item on one line so a wrap falls only between items.
        let items = raw.map { $0.replacingOccurrences(of: " ", with: "\u{00A0}") }
        let text = items.dropFirst().reduce(Text(items.first ?? "").bold()) { result, item in
            Text("\(result)\(Text(" › ").foregroundStyle(.tertiary))\(Text(item).bold())")
        }
        return text
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 7))
            .accessibilityLabel(raw.joined(separator: ", then "))
    }

    /// Width of a step's number column plus spacing, for aligning content under step text.
    private static let stepIndent: CGFloat = 24

    private func steps(from start: Int = 1, _ lines: String...) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(start + index).")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: Self.stepIndent - 6, alignment: .trailing)
                    Text(LocalizedStringKey(line))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func secondary(_ text: String) -> some View {
        Text(LocalizedStringKey(text))
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func callout<Content: View>(_ symbol: String, _ title: String,
                                        @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: symbol)
                .font(.headline)
            content()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 9))
    }

    private func continueButton(_ action: @escaping () -> Void) -> some View {
        Button("Continue", action: action)
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
    }

    private func backButton(_ action: @escaping () -> Void) -> some View {
        Button("Back", action: action)
            .keyboardShortcut(.cancelAction)
    }

    private var endSetupButton: some View {
        Button("End Setup…") { setup.ending = true }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
    }

    private var finishWithoutRecoveryButton: some View {
        Button("Finish Without Recovery") { run(setup.finishSetup) }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
    }

    private func shareOrOpen(_ title: String, send instruction: String, expecting reply: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if setup.share == nil {
                actions { Button(title) { run(setup.resumeSharing) } }
            }
            shareFile(instruction)
            dropZone("Drag \(reply) here.")
        }
    }

    // MARK: Partner pages

    /// Answers an invitation: LockIt creates and saves the PIN, then seals it to the setup Mac,
    /// with the partner's recovery details if they were asked for.
    @ViewBuilder private var reply: some View {
        let device = setup.answeringDevice
        page("Reply to the invitation", minHeight: 0) {
            if setup.share == nil {
                if setup.answeringPartner != nil {
                    Text("You already replied to this invitation. Creating the reply again sends the same PIN.")
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("You’ll hold the Screen Time PIN for \(device). LockIt creates it and saves it on this Mac. Continue only if this invitation came from your partner.")
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let request = setup.invitationRecovery {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        if request.expires > context.date {
                            recoveryFields(expiry: request.expires, optional: true)
                        } else {
                            secondary("The recovery part of this invitation expired. Send the PIN alone; \(device) can resend the recovery request.")
                        }
                    }
                }
            } else {
                shareFile("Send this reply to your partner.")
                if let pin = setup.repliedPIN { keepCopyTip(pin) }
            }
        } leading: {
            EmptyView()
        } trailing: {
            if setup.share == nil {
                Button("Create Reply") { run(setup.makeReply) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            } else {
                doneButton
            }
        }
    }

    /// Approves one edit by sending the chosen held PIN, sealed to the request's one-time key.
    @ViewBuilder private var approveEdit: some View {
        let device = setup.editRequest?.request.device ?? "a device"
        page("Approve an edit for \(device)", minHeight: 0) {
            if setup.share == nil {
                Text("\(device)’s owner wants to change its Screen Time settings. Approving sends the PIN so their Mac can type it. They won’t see it, but while Screen Time is unlocked they could change any of its settings.")
                    .fixedSize(horizontal: false, vertical: true)
                if let expiry = setup.editRequest?.request.expires {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        if expiry > context.date {
                            VStack(alignment: .leading, spacing: 12) {
                                if setup.saved.partners.isEmpty {
                                    secondary("You don’t hold a PIN for this device.")
                                } else {
                                    Picker("PIN to send", selection: $setup.approvingID) {
                                        ForEach(setup.saved.partners) { partner in
                                            Text("\(partner.device), added \(partner.addedAt.formatted(date: .abbreviated, time: .omitted))")
                                                .tag(Optional(partner.id))
                                        }
                                    }
                                    .pickerStyle(.radioGroup)
                                }
                                secondary("Approve by \(expiry.formatted(date: .omitted, time: .shortened)). To decline, don’t reply.")
                            }
                        } else {
                            secondary("This request expired. Ask \(device)’s owner to send a new one.")
                        }
                    }
                }
            } else {
                shareFile("Send this approval to your partner.")
            }
        } leading: {
            EmptyView()
        } trailing: {
            if setup.share == nil {
                Button("Approve") { run(setup.approveEdit) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(setup.approvingID == nil)
            } else {
                doneButton
            }
        }
    }

    /// Answers a resent recovery request with the partner's recovery details.
    @ViewBuilder private var recovery: some View {
        let device = setup.answeringDevice
        page("\(device) resent its recovery request", minHeight: 0) {
            if setup.share == nil {
                Text(setup.answeringPartner?.recoverySent == true ?
                     "The details you sent couldn’t be used in time. Enter them again." :
                     "You sent the PIN without recovery details. To link your iCloud account, enter them now.")
                    .fixedSize(horizontal: false, vertical: true)
                if let expiry = setup.recoveryRequestExpiry {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        if expiry > context.date {
                            recoveryFields(expiry: expiry, optional: false)
                        } else {
                            secondary("This request expired. Ask \(device) to resend it.")
                        }
                    }
                }
            } else {
                shareFile("Send this reply to your partner.")
            }
        } leading: {
            EmptyView()
        } trailing: {
            if setup.share == nil {
                Button("Create Reply") { run(setup.makeRecoveryReply) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            } else {
                doneButton
            }
        }
    }

    /// The partner's iCloud recovery details, with what they're trusting the setup side with.
    private func recoveryFields(expiry: Date, optional: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("\(setup.answeringDevice)’s setup asks for your iCloud account for passcode recovery. Their Mac will type it into Apple’s recovery screen. If they follow the steps, they won’t see your password, but they could easily cheat to get it.")
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 4) {
                Text("It’s highly recommended to:")
                Text("• use a new iCloud account linked to nothing valuable,")
                Text("• only do this with someone you’d trust with the password, or")
                Text(optional ?
                     "• leave these blank to skip recovery. Without it, they can bypass the lock with their own iCloud account." :
                     "• skip recovery by not replying. Without it, they can bypass the lock with their own iCloud account.")
            }
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            secondary("Reply by \(expiry.formatted(date: .omitted, time: .shortened)) for these details to be used.")
            TextField("iCloud email or phone", text: $setup.account)
                .textFieldStyle(.roundedBorder)
            SecureField("iCloud password", text: $setup.password)
                .textFieldStyle(.roundedBorder)
            if setup.isLocal {
                secondary("Tests fill in a sample account. Don’t enter real details.")
            }
        }
    }

    /// Suggests keeping the PIN somewhere else as well, so losing this Mac doesn't lose it.
    private func keepCopyTip(_ pin: String, showingPIN: Bool = true) -> some View {
        callout("key", "Keep a copy of the PIN") {
            secondary("Also save it somewhere you keep passwords, such as the Passwords app, in case this Mac is lost.")
            HStack(spacing: 12) {
                if showingPIN {
                    Text(pin).font(.body.monospacedDigit().bold()).textSelection(.enabled)
                }
                Button("Copy PIN") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(pin, forType: .string)
                }
            }
        }
    }

    /// Ends a partner step and shows where the PIN is kept.
    private var doneButton: some View {
        Button("Done") { setup.go(.held) }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
    }

    private var held: some View {
        let entries = setup.saved.partners
        return page(setup.isLocal ? "Test PINs" : "Held PINs", minHeight: 0) {
            if entries.isEmpty {
                secondary("PINs you hold for others appear here.")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(entries) { partner in
                        heldRow(partner)
                        if partner.id != entries.last?.id { Divider() }
                    }
                }
            }
            .frame(maxHeight: entries.isEmpty ? 0 : min(CGFloat(entries.count) * 52, 208))
            if let pin = setup.displayedPIN { keepCopyTip(pin, showingPIN: false) }
        } leading: {
            EmptyView()
        } trailing: {
            EmptyView()
        }
    }

    private func heldRow(_ partner: PartnerSetup) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(partner.device)
                Text("Added \(partner.addedAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if setup.displayedID == partner.id, let pin = setup.displayedPIN {
                Text(pin).font(.body.monospacedDigit().bold()).textSelection(.enabled)
            }
            Button(setup.displayedID == partner.id ? "Hide" : "Reveal") {
                setup.showPIN(partner)
            }
            Menu {
                if setup.canResendReply(partner) {
                    Button("Resend Reply") { run { try setup.resendReply(partner) } }
                }
                Button("Remove PIN…", role: .destructive) { setup.removing = partner }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel("PIN actions")
        }
        .padding(.vertical, 8)
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
    }

    private func run(_ action: () throws -> Void) {
        do { try action() }
        catch { setup.report(error) }
    }

    private func runAsync(_ action: @escaping @MainActor () async throws -> Void) {
        Task {
            do { try await action() }
            catch { setup.report(error) }
        }
    }
}
