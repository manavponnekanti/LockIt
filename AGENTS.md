# LockIt maintainer handoff

## Release baseline

- The current release is on [GitHub Releases](https://github.com/manavponnekanti/LockIt/releases). Build 22 is the first with Sparkle updates. The app is version 1.0, with bundle ID `com.local.lockit` and a macOS 15 deployment target. `Info.plist` defines the app version, the `.lockit` document association (`com.local.lockit.exchange`), and `NSBluetoothAlwaysUsageDescription`.
- The deliverable is [LockIt.dmg](dist/LockIt.dmg). It contains the ad-hoc-signed universal app (arm64 and x86_64) and an Applications shortcut.
- Build 19 replaces both earlier input paths with one Bluetooth keyboard transport for iPhone and iPad. iPhone Mirroring, Universal Control, the Karabiner client (`LockItKeyboard`), and the administrator prompt are gone. The setup flow now shows one step per page, each with an explicit Settings path. The home screen has a single **Set Up an iPhone or iPad** entry.
- Build 20 changes:
  - The Developer Mode toggle appears only when the LockIt menu is opened with Option held. `OptionKey` watches `flagsChanged`.
  - Test in Notes is limited to Developer Mode and local tests.
  - Bluetooth permission is requested at launch. Later requests come from **Request Bluetooth Access…**, the home-screen link, and the status line.
  - The completion page has a forget-this-Mac reminder.
  - A passcode-change tip appears when `HostSetup.recoveryLinked` is true.
- Build 21 changes:
  - The step captions and the iPhone/iPad picker are removed. Wording is device-generic, and `deviceKind` stays only for archive compatibility and the developer test modes.
  - Every page uses `page(title, minHeight:) { body } leading: { … } trailing: { … }`. Secondary actions go bottom-left. Back and the primary action go bottom-right. Setup pages share a 250 pt minimum height.
  - Bluetooth permission is requested at launch whenever authorization is `.notDetermined`, not just once. Each ad-hoc rebuild resets the macOS grant.
- Build 21 DMG SHA-256 is `ba252a80be49e1b0907a958d98d12aeec8c34508d6edcfe7e6438c413ce1c900`.
- Build 18 shipped the Mirroring and Karabiner paths, and its DMG SHA-256 was `fc70bcd7b46ec57b5cb2c72f8a2be1f01d1ebe36e1a053260db6a89502d9396f`.
- Source lives at github.com/manavponnekanti/LockIt. `.build/`, `.swiftpm/`, and `dist/` are ignored. Release DMGs are attached to GitHub releases.

The [README](README.md) is the user guide.

## Source map

| File | Responsibility |
| --- | --- |
| [App.swift](Sources/LockIt/App.swift) | SwiftUI screens, paged setup flow, open/import handling, share sheet, recovery, Held PINs, and the Developer Mode menu. |
| [Setup.swift](Sources/LockIt/Setup.swift) | Setup state machine, page state (`Prep`, `Entry`, `PasscodeRoute`), partner exchange, typing actions, recovery enrollment, and archive compatibility. |
| [BluetoothKeyboard.swift](Sources/LockIt/BluetoothKeyboard.swift) | BLE HID-over-GATT keyboard peripheral, connection state, and U.S. layout key mapping. |
| [Exchange.swift](Sources/ScreenTimeExchange/Exchange.swift) | Versioned packets, HPKE encryption, session and kind checks, random PIN generation, and payload validation. |
| [Platform.swift](Sources/LockIt/Platform.swift) | Keychain and attachment I/O. |
| [build-app.sh](build-app.sh), [Info.plist](Info.plist), [Assets](Assets/) | Build and disk image, bundle identity and permissions, app icon, and App Limits reference image. |

## Exchange and state

The **setup Mac** is next to the iPhone or iPad. The **partner Mac** holds the PIN and can be remote. Both use the same app. Users share attachments through the macOS share sheet in an existing trusted conversation. There is no LockIt server, account directory, or automatic transport. The invitation carries an unencrypted public key, a device label, and a 48-hour expiry. Its provenance comes from the conversation.

1. The setup Mac sends `invitation`. The partner accepts, stores their private key, and returns `join` sealed to the setup Mac’s public key.
2. The setup Mac creates a random four-digit PIN and a 32-byte receipt challenge. It seals `pin` to the partner’s key and keeps a separate encrypted `localPIN` for installation.
3. The partner saves the PIN to Keychain before returning a sealed `receipt`. Reopening the same PIN attachment offers the previous receipt again. `Setup` checks that the receipt matches the session and challenge before enabling entry.
4. The user chooses **Fill PIN** and then **Repeat PIN**. LockIt types the PIN into the open Screen Time prompt each time. The user confirms that the device accepted both entries. At confirmation, `Setup` drops the local PIN packet. The partner can later reveal the stored PIN under **Held PINs**.

`Packet` uses CryptoKit HPKE with X25519, HKDF-SHA256, and ChaCha20-Poly1305. Packet version, session UUID, and packet kind are bound to the encryption context. The recipient’s key opens its copy of the PIN. The setup Mac temporarily has the key to its distinct installation copy. Keep import checks bound to the current session and state, including the 16 KiB attachment limit and rejection of internal packet kinds as top-level imports.

**Optional first-time recovery** follows PIN confirmation. The setup Mac first types sample text so the user can verify that the password field is masked. **Clear Field** then removes the sample. It generates a separate one-time recovery key and sends an authenticated `enrollmentRequest` valid for 24 hours. The partner sends an authenticated `enrollmentReply` containing the account address and a password packet sealed to the one-time key. The setup Mac types the account address with **Fill Email**. It decrypts the password only for **Fill Password**. The user submits Apple’s form and confirms the outcome. The password packet is held in memory after import, so following a relaunch the reply can be reopened while the request is still valid. After a successful fill the app clears the reply and drops the one-time key. Finishing without recovery keeps the partner-held PIN as the way back in.

### Persistence and upgrades

- `UserDefaults` holds the regular archive at `LockIt.setup.v1`. It contains one optional host setup, partner entries, state, and encrypted pending packets. The real-device tests use `LockIt.iPhoneTest.v1` and `LockIt.iPadTest.v1`. Practice keeps its state and keys in memory.
- Keychain service `com.local.lockit` stores keys and held PINs under `<session UUID>.<role>`. Real-device test accounts have the `test.` prefix. Normal completion drops setup-side keys. Explicit removal under **Held PINs** removes the partner’s stored PIN and key.
- Old host archives with a missing `deviceKind` default to iPhone. `deviceKind` now affects only labels. Old post-PIN recovery steps load as complete. Older Held PINs entries can recover their added date from the Keychain item’s creation date. Preserve these migrations when editing the archive types.
- Attachment copies are written to the per-user temporary `LockIt` directory. Clean generated files separately from the settings archive and Keychain. Keep any held PIN that may still be active on a device, including real-device test PINs.

## Setup flow

Page state that does not need to survive a relaunch is held in memory in `Setup`. Persisted `Step` values are unchanged from build 18.

- **Prepare** (`Setup.Prep`, before `createHost`). The pages cover Share Across Devices, a temporary passcode, App Limits, and the device name.
- **Exchange** (`invitation`, `awaitingReceipt`). Share or pass attachments as before. The Share button sits inline on host pages.
- **Enter PIN** (`pinReady`/`verifyPIN`, `Setup.Entry`). The pages are Connect (pairing status and the Notes test), Open Prompt, and Enter. Open Prompt offers two routes: **Change Passcode**, or **Add Recovery**, which turns the passcode off and then uses Lock Screen Time Settings. Each route lists its own steps. **Type It** types the current passcode digits that the user enters on the Mac. **Fill PIN** sets `pinFilled`. **Repeat PIN** persists `verifyPIN`, which enables **PIN Accepted**. After a relaunch the flow resumes on the Connect page.
- **Completion.** `finishWithRecovery()` from **Apple Accepted Recovery** sets `recoveryLinked`. It is decoded with `decodeIfPresent`, so older archives load. When set, the completion page shows the change-don’t-remove passcode tip.
- **Recovery** (`checkEnrollmentField` → `awaitingEnrollmentReply` → `confirmEnrollment`). The steps are Type Test Text with Clear Field, then sharing the request, then Fill Email and Fill Password with Clear Field.

## Device input

The setup Mac acts as a Bluetooth Low Energy keyboard (HID over GATT) named **LockIt Keyboard**. The user pairs it under **Settings › Bluetooth**. The same path serves iPhone and iPad. `requestAccess()` creates a non-advertising manager when authorization is undetermined. It opens Privacy › Bluetooth when access is denied, because macOS prompts only once. `start()` is the only path that publishes services.

- `BluetoothKeyboard.start()` runs when a host page with a typing step appears (`pinReady` through `confirmEnrollment`). `stop()` runs from `finishSetup`, `endHost`, and when a local test exits. It removes the services, which disconnects the device.
- It publishes the HID, Device Information, and Battery services with full SIG UUIDs. HID attributes are encrypted. It handles report and boot protocols, sends an initial all-keys-up report on subscribe, and sends explicit key-down and key-up reports. When CoreBluetooth’s send queue is full, it waits and retries. This is the field-tested prototype code.
- A self-managed `advertisingRequested` flag deduplicates advertising requests, fixing the prototype’s “Advertising has already started” error. Advertising stops when a device subscribes and restarts when the last device leaves.
- Typing requires exactly one subscribed device. The central is captured when a send starts. Each report checks that this central is still the only subscriber, and the send aborts with `Issue.disconnected` on loss or change. `.multiple` blocks typing until the extra device disconnects.
- `Setup.typeOnDevice` counts down for two seconds, then types. Text must be printable ASCII. The key table assumes a U.S. layout. Digits use the top row, which was field-tested. Punctuation may differ on other hardware layouts, so the Notes test is the check. **Clear Field** sends ⌘A, then 40 backspaces, because the on-screen keyboard is hidden while the Mac is connected.
- Secrets reach only HID reports. LockIt keeps them out of logs, files, process arguments, and the pasteboard. The prototype’s `result.txt` logging was dropped. The device shows dots for PIN and password fields, and the UI asks the user to look away during PIN entry.
- Bonded devices reconnect automatically when LockIt advertises again. The completion page suggests **Forget This Device** to restore the on-screen keyboard.

### Field history and open checks

The standalone prototype (`/private/tmp/lockit-ble.NOxtmI/`, a scratch path that may be purged) passed these checks on macOS 27.3 on both an iPhone and an iPad. Notes received `LockIt7!`. `1234` advanced the first new Screen Time PIN prompt. The recovery password field showed eight masked characters.

Build 19 has passed only the Practice walkthrough and compilation. These checks are still needed on real devices through the packaged app:
- Pairing under the new name, and reconnection after app and OS restarts.
- Fill PIN and Repeat PIN in both passcode routes.
- Type It (current passcode), plus the ⌘A behaviour of Clear Field.
- Fill Email and Fill Password on Apple’s recovery screen.
- Disconnecting mid-entry, and switching between two paired devices.

Comparable projects: [Darwin BT Remote](https://github.com/jqssun/darwin-bt-remote) (AGPL; LockIt’s code is independent) · [Clak CoreBluetooth HID notes](https://github.com/sryo/clak/blob/main/docs/corebluetooth-hid-notes.md).

## Build, signing, and updates

```sh
./build-app.sh                 # universal build → dist/LockIt.dmg
./release.sh "Release notes"   # bump build, build, sign, tag, publish to GitHub Releases
```

- **Code signing.** The app is signed with **LockIt Self-Signed**, a self-signed code-signing certificate valid until 2125 that lives in the maintainer’s login keychain. Its designated requirement pins the certificate hash, so Bluetooth permission, Keychain ACLs, and Sparkle’s code-signature check survive updates. Back up that identity (Keychain Access › export as .p12). Losing it means the next build looks like a different app. There is no notarization, so first installs need **Open Anyway**.
- **No hardened runtime.** Library validation would reject Sparkle because it is signed without a Team ID. `build-app.sh` signs Sparkle inside-out: the XPC services, Autoupdate, Updater.app, the framework, then the app.
- **Sparkle 2.11.0.** It comes in as a SwiftPM binary target. The framework is copied into `Contents/Frameworks`, and the rpath is set in `Package.swift`.
  - `Info.plist` carries `SUFeedURL`, `SUPublicEDKey`, and `SUEnableAutomaticChecks`. The feed is `https://github.com/manavponnekanti/LockIt/releases/latest/download/appcast.xml`.
  - The EdDSA private key is stored in the login keychain under account `LockIt`. Export it with `generate_keys --account LockIt -x <file>` and keep it offline. Anyone holding it can push updates to every installed copy.
- **Releases.** Each GitHub release `v<version>-<build>` holds three assets:
  - a versioned DMG, which the appcast enclosure points to;
  - `appcast.xml`, which lists only that build;
  - `LockIt.dmg`, a stable first-install link via `releases/latest/download/LockIt.dmg`.
- **Bootstrap.** Builds 18–21 had no updater, so installed copies need one manual install of build 22 or later.

### Manual checks

- **Practice Without a Device** (**LockIt → Developer Mode → Test Locally…**) runs both exchange roles, every setup page, Held PINs, and sample recovery on one Mac. It simulates typing.
- **Test in Notes** (Connect page, Developer Mode or local tests only) types `LockIt7!` into a blank note on the paired device.
- **Test With My iPhone** and **Test With My iPad** type on a real device and set an actual PIN, which is held under **Test PINs**. Use a disposable setup. Clear any recovery sample without submitting it. Retrieve the test PIN before removing the temporary passcode or deleting its saved record.
