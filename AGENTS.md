# LockIt maintainer handoff

## Release baseline

- **Source:** github.com/manavponnekanti/LockIt, a **public** repo whose default branch is `main`.
- **Releases:** published on [GitHub Releases](https://github.com/manavponnekanti/LockIt/releases) and delivered to installed copies by Sparkle. The latest build is the highest `v1.0-<build>` tag. Build 22 was the first with Sparkle.
- **Bundle:** ID `net.ponnekanti.lockit`, version 1.0, macOS 15 deployment target. Builds 22 and earlier used `com.local.lockit`. `Info.plist` holds the build number (`CFBundleVersion`), the `.lockit` document type (`net.ponnekanti.lockit.exchange`), `NSBluetoothAlwaysUsageDescription`, and the Sparkle keys.
- **Deliverable:** a universal (arm64 + x86_64) DMG containing the signed app and an Applications shortcut.
- **Ignored paths:** `.build/`, `.swiftpm/`, and `dist/` are ignored. Release DMGs live only on GitHub releases.

The [README](README.md) is the end-user guide. Keep build, release, and developer details out of it.

### Build history

- **18:** shipped iPhone Mirroring and Universal Control/Karabiner input. DMG SHA-256 `fc70bcd7b46ec57b5cb2c72f8a2be1f01d1ebe36e1a053260db6a89502d9396f`.
- **19:** one Bluetooth keyboard transport for iPhone and iPad replaced Mirroring, Universal Control, the Karabiner client (`LockItKeyboard`), and the admin prompt. The setup flow moved to one step per page with explicit Settings paths, and the home screen got a single **Set Up an iPhone or iPad** entry.
- **20:**
  - The Developer Mode toggle appears only with Option held when opening the LockIt menu. The implementation was replaced in build 23.
  - Test in Notes was limited to Developer Mode and local tests. Build 24 removed it.
  - Bluetooth access is requested at launch, with backups in **Request Bluetooth Access…**, the home-screen link, and the status line.
  - The completion page has a forget-this-Mac reminder.
  - A passcode-change tip appears when `HostSetup.recoveryLinked` is true.
- **21:**
  - Step captions and the iPhone/iPad picker were removed, and wording is device-generic. `deviceKind` remains only for archive compatibility and the developer test modes.
  - Every page uses `page(title, minHeight:) { body } leading: { … } trailing: { … }`. Secondary actions go bottom-left; Back and the primary action go bottom-right. Setup pages share a 250 pt minimum height.
  - Bluetooth access is requested at launch whenever authorization is `.notDetermined`.
- **22:**
  - Switched from ad-hoc to self-signed code signing.
  - Added Sparkle updates and **Check for Updates…**.
  - The repo and first GitHub release were created. Builds 18–21 can’t update themselves, so they need one manual install of build 22 or later.
- **23 (unreleased):**
  - The bundle ID changed to `net.ponnekanti.lockit` and the document type to `net.ponnekanti.lockit.exchange`.
  - On first launch, `Setup.migrateLegacyDefaults` copies `LockIt.setup.v1`, the test archives, and `LockIt.developerMode` from the `com.local.lockit` defaults domain. The old domain is never modified.
  - macOS treats the renamed app as a new one, so expect a new Bluetooth prompt and a one-time Keychain prompt for existing items.
  - Sparkle may not install across a bundle-ID change, so build 22 installs should be replaced by hand once.
  - Developer Mode reveal was rebuilt. SwiftUI always creates the toggle and refreshes its menu items as the menu opens, so a state-driven `if` can’t hide it in time.
    - `DeveloperMenuReveal` installs itself as a proxy `NSMenuDelegate` on the app menu when `NSMenu.didBeginTrackingNotification` fires. It forwards to SwiftUI’s delegate, then sets `isHidden` in `menuNeedsUpdate` and `menuWillOpen`.
    - It reads Option from both `NSEvent.modifierFlags` and the opening event. Synthetic Option-clicks from automation tools don’t carry Option, so check this by hand.
  - README.md is now a user guide. Build and release details live only here.
- **24:**
  - Removed the Notes test and the masked password-field check. Typing has already worked by the time recovery starts, and Apple shows the password field only after **Next**.
  - The connect and forget steps name both **LockIt Keyboard** and the Mac’s computer name.
- **25:**
  - The passcode route is a radio group: “Keep the current iCloud recovery, or skip recovery” or “Add a new iCloud recovery account”.
  - The current-passcode field sits inside the steps, after step 2. `steps(from:)` continues numbering around it.
  - Settings paths stay on one line (`lineLimit(1)`, `minimumScaleFactor(0.8)`).
  - The route now carries through: **PIN Accepted** on the keep/skip route finishes setup directly, and only the add-recovery route shows the recovery offer. The route is in memory only, so after a relaunch at `offerEnrollment` the offer still appears, with **Skip Recovery**.
- **26:**
  - Route labels: “Keep the current iCloud recovery, or skip it” and “Link your partner’s iCloud (hardest to bypass)”.
  - On the keep/skip route, and when setting the temporary passcode, the steps tell the user to swipe down to dismiss Apple’s recovery-account prompt. Apple shows it whenever no recovery account is set.
  - The recovery key is memory only, and requests last five minutes. Expiry shows live, with **Send New Request**.
  - The partner’s page warns that the setup side could easily cheat to see the password. It recommends a new iCloud account linked to nothing valuable, only doing this with someone they’d trust with the password, or skipping recovery. It also shows the request’s expiry.
  - The keep/skip route and the recovery offer note that without a recovery account the lock can be bypassed with the device’s own iCloud account.
  - App-specific passwords were considered and rejected. Apple accepts them only in third-party apps for iCloud mail, contacts and calendars, not on its own recovery screen.
- **27:**
  - Fixed: after a partner opened an encrypted PIN, Held PINs showed “Share its receipt” but drew the Share button only in local tests, so real partners couldn’t send the receipt. The button now shows whenever a receipt is prepared.
  - Each held PIN’s ⋯ menu has **Share Receipt** (`Setup.shareReceipt`), which resends the stored receipt without reopening the PIN attachment.
- **28:**
  - The passcode route picker is gone (`PasscodeRoute` removed). Entry always uses **Change Screen Time Passcode**. The temporary passcode never gets a recovery account, so Apple asks for one after the new PIN; the user leaves it open and chooses **PIN Accepted**, which always leads to the recovery offer. The offer notes it can be skipped if recovery was linked in an earlier setup. Turning the passcode off is no longer used.
  - The completion tip now says to change the passcode with LockIt rather than turn it off, without the interim change to 1234.
  - Keychain items moved to service `net.ponnekanti.lockit`, labelled `LockIt`, so prompts name LockIt. Old items are copied on first read; that one read can still prompt with the old name, because a prompt’s name is fixed in the item’s access list when it’s created.
  - Removed the App Limits example image and **View Example…** (out of date), and the “Time Allowances” note.
  - Page changes animate: the incoming page drifts 24 pt and fades in from the right going forward, from the left going back; the outgoing page fades. `Setup.flowPosition` orders every page of both roles, and `isMovingForward(to:)` compares it with the last page drawn.
  - Partner side: opening an encrypted PIN (or **Share Receipt** in Held PINs) shows **PIN received** with the receipt, **Provide a Recovery Address** (a page with the slot for the recovery request), and **Done**. The partner’s encrypted recovery reply page also has **Done**. Done goes to Held PINs.
  - Attachments can be dropped anywhere on the window (`Attachments.packet(from:)` reads files and file promises).
  - Draggability is shown, not told. A prepared attachment is a Finder-style file tile (`fileTile`): the document icon and name, an open-hand pointer (`pointerStyle(.grabIdle)`), a lift on hover (`Setup.fileHovered`), and a drag preview of the icon and name. Beside it sit the page’s one instruction (“Send this … to your partner.”) and **Share…** (`shareFile(_:)`). Pages that wait for a reply show the matching empty slot (`dropZone`): a dashed tile holding a faded icon, which lights up while a file is over the window, with its instruction (“Drag … here.”) and **Choose File…**. Keep each page’s instruction beside its card or slot, not in the paragraph above it. The toolchain can’t expand `@State`, so view state lives on `Setup`.
  - The partner’s invitation page is split: **Reply to the invitation** (accept, then share the reply and Continue) and **Hold a PIN** (the slot for the encrypted PIN), tracked by `Setup.awaitingPIN`.
  - Local tests run as two windows, **Setup Mac** and **Partner Mac** (`Setup.Side`, `Setup.LocalTest`), with the real pages and wording and no pass-through button. Attachments move between them by drag, Choose File…, or Share. Tests start at the first prep page. Practice counts down before simulated typing and finishes with recovery linked; device tests prefill a sample recovery account and finish without linking.
  - A device test’s partner side keeps its own archive (`LockIt.iPhoneTest.partner.v1`, `LockIt.iPadTest.partner.v1`). On first use it copies Test PINs from the combined archive, and the setup side then drops its copy.
- **29:**
  - The exchange is two attachments: **invitation → reply**. The partner creates the PIN (`PartnerReply`), saves it, then seals it to the invitation’s key. `join`, `pin`, `receipt`, `localPIN` and the challenge are gone. Packets are now version 2; attachments from build 28 and earlier are rejected.
  - Recovery is chosen before the invitation (`Prep.recovery`, `HostSetup.wantsRecovery`). With recovery, the invitation carries a one-time `RecoveryRequest` key, held only in memory and valid for 7 minutes (`Setup.recoveryLifetime`) from when the invitation is made. The partner’s reply page has the recovery fields and warnings; leaving them blank skips recovery.
  - After **PIN Accepted**: no recovery → complete; usable details → `fillRecovery` / `confirmRecovery`; otherwise `resendRecovery`, which explains why (`RecoveryGap`: expired, closed, notSent) and offers **Resend Request**: a recovery-only `recoveryRequest` with a fresh one-time key, answered by `recoveryReply`. The partner’s page for it says the request was resent.
  - Keychain is no longer used. Held PINs, partner keys and the setup Mac’s session key live in the defaults archive (`LockIt.archive.v2`; tests `LockIt.<device>Test.setup.v2` / `.partner.v2`). On first launch `Setup.migrateLegacyArchives` moves each held PIN from the `*.v1` archives and Keychain (`LegacyKeychain`, both service names) into the new archive, then deletes the Keychain items and the old archive. Setups in progress are dropped. PINs that can’t be read yet stay in the old archive and are retried at the next launch, with a notice on the home screen.
  - Legacy configuration support was removed: `migrateLegacyDefaults` (`com.local.lockit` defaults), legacy `Step` names, and the combined test archive. There was only one installed user, on build 28.
  - Passed the Practice walkthrough on all three routes: recovery within 7 minutes, recovery expired then resent, and skip. Not yet checked by hand: **Resend Reply** in the Held PINs menu, and the migration with real build 28 data.
  - The partner’s reply page and Held PINs (when a PIN is revealed) suggest also saving the PIN somewhere else, with **Copy PIN**. Held PINs’ ⋯ menu has **Resend Reply** while the invitation is still valid, replacing **Share Receipt**.
- **30:**
  - **Edit Screen Time Settings** on Home. The setup Mac sends `editRequest` (in the clear: a one-time key, a device label, the original setup session if known, and a 10-minute expiry, `Setup.editLifetime`). The partner picks the held PIN to send (preselected by session, else by a unique name match) and returns `editApproval`, sealed to the one-time key. The setup Mac then connects as a keyboard, and **Type PIN** can be used as many times as Screen Time asks for the passcode; **Done Editing** drops the PIN and key (`EditSession`, memory only). The 10 minutes cover only receiving the approval.
  - The completion and edit-finished pages no longer show the forget-this-Mac reminder or the change-don’t-remove passcode tip. `keyboard.stop()` already disconnects the device when setup or an edit finishes, and later changes go through **Edit Screen Time Settings**.
  - Passed Practice: remembered device, Forget then request by name (case-insensitive match preselected), repeated **Type PIN**, **Done Editing**, and rejection of an approval after the edit ended or was cancelled. Not yet checked: expiry and **Request Again**, and a real device unlocking App Limits.
  - The setup Mac now remembers each device it sets up (`Archive.devices`, `SetUpDevice`), recorded in `finishSetup`. **Forget** on the edit page removes the record only.
- **31:**
  - `EditApproval` carries `setup` (the held PIN’s session). When an edit was requested by typed name, the setup Mac adds that device to `Archive.devices` on receiving the approval, so later edits list it. This covers devices set up before build 30, whose setup Mac kept no record. `setUpAt` is then the date it was remembered, and `deviceKind` and `recoveryLinked` are unknown (iPhone, false); both are labels only.

## Source map

| File | Responsibility |
| --- | --- |
| [App.swift](Sources/LockIt/App.swift) | SwiftUI screens, paged setup flow, open/import handling, share sheet, recovery, Held PINs, and the Developer Mode menu. |
| [Setup.swift](Sources/LockIt/Setup.swift) | Setup state machine, page state (`Prep`, `Entry`, `flowPosition`), partner reply and recovery requests, typing actions, the archive, and the one-time move from build 28. |
| [BluetoothKeyboard.swift](Sources/LockIt/BluetoothKeyboard.swift) | BLE HID-over-GATT keyboard peripheral, connection state, and U.S. layout key mapping. |
| [Exchange.swift](Sources/ScreenTimeExchange/Exchange.swift) | Versioned packets, HPKE encryption, session and kind checks, random PIN generation, and payload validation. |
| [Platform.swift](Sources/LockIt/Platform.swift) | Attachment I/O, and `LegacyKeychain` for reading build 28’s held PINs during migration. |
| [build-app.sh](build-app.sh), [Info.plist](Info.plist), [Assets](Assets/) | Universal build, signing, Sparkle bundling, and disk image; bundle identity, permissions, and Sparkle keys; app icon. |
| [release.sh](release.sh), [Package.swift](Package.swift) | GitHub release and Sparkle feed publishing; Sparkle dependency pin and rpath. |

## Exchange and state

The **setup Mac** is next to the iPhone or iPad. The **partner Mac** holds the PIN and can be remote. Both use the same app. Users share attachments through the macOS share sheet, or by dragging the file icon, in an existing trusted conversation. Received attachments open by double-click, drop, or **Choose File…**. There is no LockIt server, account directory, or automatic transport. Provenance comes from the conversation.

1. The setup Mac sends `invitation`, in the clear: its session public key, a device label, a 48-hour expiry and, if the user chose recovery, a `RecoveryRequest` (a one-time public key and a 7-minute expiry). The one-time private key stays only in memory.
2. The partner chooses **Create Reply**. LockIt generates a random four-digit PIN and a partner key, saves both to the archive **before** sealing anything, then returns `reply` (`PartnerReply`: PIN, partner public key, optional `RecoveryDetails`) sealed to the session key. The recovery password inside is sealed again to the one-time key (`recoveryPassword`). Reopening the invitation, or **Resend Reply** in Held PINs, seals the same PIN again.
3. The setup Mac opens the reply, keeps the PIN in its archive until the device accepts it, and keeps usable recovery details in memory.
4. The user chooses **Fill PIN** and then **Repeat PIN**, and confirms with **PIN Accepted**. The setup Mac then drops its copy of the PIN.

`Packet` uses CryptoKit HPKE with X25519, HKDF-SHA256, and ChaCha20-Poly1305. Packet version (2), session UUID, and packet kind are bound to the encryption context. Keep import checks bound to the current session and state, including the 16 KiB attachment limit and rejection of `recoveryPassword` as a top-level import.

**Editing** after setup: `editRequest` → `editApproval` (see build 30). The approval carries the current PIN; nothing on the device or the partner side changes.

**Recovery** is chosen on the setup side before the invitation is created. After **PIN Accepted**, if the reply’s details still match the in-memory one-time key and haven’t expired, the fill page types the account with **Fill Email** and decrypts the password only for **Fill Password**, then the user confirms with **Apple Accepted Recovery**. Otherwise the resend page explains why (`RecoveryGap`) and **Resend Request** sends a `recoveryRequest`, authenticated by the session key and sealed to the partner key, with a fresh 7-minute one-time key. The partner answers with `recoveryReply`, authenticated by the partner key. Quitting LockIt loses the one-time key; the pages then say so and offer the resend. **Finish Without Recovery** is always available, and the partner-held PIN remains the way back in.

### Persistence and upgrades

- `UserDefaults` holds the archive at `LockIt.archive.v2`: one optional host setup and the held PINs. Device tests use `LockIt.iPhoneTest.setup.v2` / `LockIt.iPhoneTest.partner.v2` (and the iPad equivalents). Practice keeps everything in memory.
- `Archive.devices` lists devices this Mac set up (session, name, kind, date, recovery), decoded with `decodeIfPresent` so earlier v2 archives load.
- Nothing is stored in Keychain. The setup Mac’s session key and PIN are in the archive until setup finishes or ends; the partner’s PINs and keys stay until removed under **Held PINs**. The archive offers no protection from the Mac’s own user, which Keychain didn’t either; the setup side can always cheat, and the partner side is the partner’s own Mac.
- Build 29 migrated build 28’s data once (`Setup.migrateLegacyArchives`, `LegacyKeychain`). Once no installed copy runs build 28 or earlier, both can be deleted. There are no other archive migrations; change archive types freely until there are more users, but keep held PINs readable.
- Attachment copies are written to the per-user temporary `LockIt` directory. Clean generated files separately from the settings archive. Keep any held PIN that may still be active on a device, including real-device test PINs.

## Setup flow

Page state that does not need to survive a relaunch is held in memory in `Setup`.

- **Prepare** (`Setup.Prep`, before `createHost`). The pages cover Share Across Devices, a temporary passcode, App Limits, the recovery choice, and the device name.
- **Invitation** (`invitation`). Share the invitation and drop in the reply. With recovery, the page shows how long the partner has to add their details.
- **Enter PIN** (`pinReady`/`verifyPIN`, `Setup.Entry`). The pages are Connect (pairing status), Open Prompt, and Enter. Open Prompt has one path, **Change Screen Time Passcode**. **Type It** types the current passcode digits that the user enters on the Mac. **Fill PIN** sets `pinFilled`. **Repeat PIN** persists `verifyPIN`, which enables **PIN Accepted**. With recovery the user leaves Apple’s recovery-account prompt open; without it they swipe it away. After a relaunch the flow resumes on the Connect page.
- **Recovery** (`fillRecovery` → `confirmRecovery`, or `resendRecovery`). Fill Email, Next, Fill Password, then **Apple Accepted Recovery** sets `recoveryLinked`. Device tests clear the sample and choose **Finish Test**. **Clear Field** is available throughout. Apple’s recovery screen shows only the account field first; the password field appears after **Next**.
- **Completion.** `recoveryLinked` is recorded on the host and in `SetUpDevice`.
- **Editing** (`Page.edit`, `Setup.EditStep`: choose → request → connect → unlock → finished; partner `Page.approveEdit`). In memory only; a relaunch abandons it.
- **Partner pages.** `reply` answers an invitation (recovery fields when asked for), `recovery` answers a resent request, and `held` lists held PINs. Write copy for each page’s current role; don’t reuse an older page’s wording.

## Device input

The setup Mac acts as a Bluetooth Low Energy keyboard (HID over GATT).
- It advertises as **LockIt Keyboard**. Once connected, iOS shows the Mac’s own computer name, because macOS doesn’t let apps change the name a device reads after connecting. The UI therefore names both (`BluetoothKeyboard.advertisedName` and `macName`).
- The user pairs it under **Settings › Bluetooth**. The same path serves iPhone and iPad. `requestAccess()` creates a non-advertising manager when authorization is undetermined. It opens Privacy › Bluetooth when access is denied, because macOS prompts only once. `start()` is the only path that publishes services.

- `BluetoothKeyboard.start()` runs when a host page with a typing step appears (`pinReady` through `resendRecovery`). `stop()` runs from `finishSetup`, `endHost`, and when a local test exits. It removes the services, which disconnects the device.
- It publishes the HID, Device Information, and Battery services with full SIG UUIDs. HID attributes are encrypted. It handles report and boot protocols, sends an initial all-keys-up report on subscribe, and sends explicit key-down and key-up reports. When CoreBluetooth’s send queue is full, it waits and retries. This is the field-tested prototype code.
- A self-managed `advertisingRequested` flag deduplicates advertising requests, fixing the prototype’s “Advertising has already started” error. Advertising stops when a device subscribes and restarts when the last device leaves.
- Typing requires exactly one subscribed device. The central is captured when a send starts. Each report checks that this central is still the only subscriber, and the send aborts with `Issue.disconnected` on loss or change. `.multiple` blocks typing until the extra device disconnects.
- `Setup.typeOnDevice` counts down for two seconds, then types. Text must be printable ASCII. The key table assumes a U.S. layout. Digits use the top row, which was field-tested. Punctuation may differ on other hardware layouts. The account address is visible when filled, so the user can check it. **Clear Field** sends ⌘A, then 40 backspaces, because the on-screen keyboard is hidden while the Mac is connected.
- On the setup Mac, secrets reach only HID reports and the settings archive. LockIt keeps them out of logs, process arguments, and the pasteboard. The partner’s **Copy PIN** is the one deliberate pasteboard use. The prototype’s `result.txt` logging was dropped. The device shows dots for PIN and password fields, and the UI asks the user to look away during PIN entry.
- Bonded devices reconnect automatically when LockIt advertises again. Finishing setup or an edit calls `stop()`, which disconnects the device and brings back its on-screen keyboard.

### Field history and open checks

The standalone prototype (`/private/tmp/lockit-ble.NOxtmI/`, a scratch path that may be purged) passed these checks on macOS 27.3 on both an iPhone and an iPad. Notes received `LockIt7!`. `1234` advanced the first new Screen Time PIN prompt. The recovery password field showed eight masked characters.

Build 19 has passed only the Practice walkthrough and compilation. These checks are still needed on real devices through the packaged app:
- Pairing under the new name, and reconnection after app and OS restarts.
- Fill PIN and Repeat PIN, with and without Apple’s recovery prompt.
- Type It (current passcode), plus the ⌘A behaviour of Clear Field.
- Fill Email and Fill Password on Apple’s recovery screen.
- Disconnecting mid-entry, and switching between two paired devices.

Comparable projects: [Darwin BT Remote](https://github.com/jqssun/darwin-bt-remote) (AGPL; LockIt’s code is independent) · [Clak CoreBluetooth HID notes](https://github.com/sryo/clak/blob/main/docs/corebluetooth-hid-notes.md).

## Build, signing, and updates

```sh
./build-app.sh                 # universal build → dist/LockIt.dmg (add --native for a local-only build)
./release.sh "Release notes"   # bump build, build, sign, commit, tag, push, publish
```

- **Code signing.** `build-app.sh` signs with **LockIt Self-Signed**, a self-signed code-signing certificate in the maintainer’s login keychain, valid until 2125. Set `LOCKIT_SIGN_IDENTITY` to override it, or `-` for ad-hoc signing in local experiments only.
  - The designated requirement pins the certificate hash, so Bluetooth permission and Sparkle’s code-signature check carry across updates.
  - `security find-identity -p codesigning` reports it as `CSSMERR_TP_NOT_TRUSTED`. That is expected, and codesign still works.
  - There is no notarization, so first installs need **Open Anyway** in Privacy & Security.
- **No hardened runtime.** Library validation would reject Sparkle because it is signed without a Team ID. `build-app.sh` signs inside-out: the XPC services, Autoupdate, Updater.app, the framework, then the app. Don’t switch to `--deep`, and don’t add `-o runtime`.
- **Sparkle 2.11.0.** It is a SwiftPM binary target pinned with `exact:` in `Package.swift`, which also sets the `@executable_path/../Frameworks` rpath. The framework is copied into `Contents/Frameworks`. The tools are in `.build/native-<arch>/artifacts/sparkle/Sparkle/bin/`.
  - `Info.plist` carries `SUFeedURL`, `SUPublicEDKey`, and `SUEnableAutomaticChecks`. The feed is `https://github.com/manavponnekanti/LockIt/releases/latest/download/appcast.xml`. Sparkle checks daily and compares `CFBundleVersion`.
  - The EdDSA private key is in the login keychain under account `LockIt`. `generate_appcast --account LockIt` reads it there.
- **Release assets.** Each release `v<version>-<build>` holds three assets:
  - `LockIt-<version>-<build>.dmg`, which the appcast enclosure points to;
  - `appcast.xml`, which lists only that build;
  - `LockIt.dmg`, the stable first-install link `releases/latest/download/LockIt.dmg`.

### Release workflow for agents

Publishing pushes code to every installed copy, and some of those copies hold other people’s PINs. **Run `release.sh` only when the user explicitly asks for a release in this conversation.** Confirm the release notes with them first. Committing and pushing ordinary changes also needs the user’s request.

1. **Prepare.** Make the change. Keep `CFBundleVersion` as it is, because `release.sh` bumps it. Run `swift build`, then `./build-app.sh --native`, and check the change in the staged app at `.build/lockit-disk-image/LockIt.app`. For UI or flow changes, run the Practice walkthrough (see Manual checks).
2. **Update docs.** Add a line to Build history above, and update README.md if user-facing behaviour changed.
3. **Commit.** `release.sh` refuses to run with a dirty tree. End commit messages with the attribution line from the session’s instructions.
4. **Release.** Run `./release.sh "Short user-facing notes"`. The notes appear in Sparkle’s update window. The script:
   1. bumps the build;
   2. runs the universal `build-app.sh`;
   3. stages the DMG, writes and EdDSA-signs `appcast.xml`;
   4. commits `Info.plist`, then tags and pushes;
   5. runs `gh release create … --latest`.
5. **Verify.**
   - The feed should name the new build: `curl -sL https://github.com/manavponnekanti/LockIt/releases/latest/download/appcast.xml | grep sparkle:version`.
   - The stable DMG link should return HTTP 200.
   - To confirm delivery, open an older installed copy and choose **Check for Updates…**.
6. **Recover from a failed release.** If the script fails after tagging or publishing:
   - Fix forward with a new release. Don’t reuse a build number: Sparkle and macOS both key on it.
   - If a bad build is already live, publish a higher build right away. Don’t delete releases, because installed copies may be mid-update.

Rules that must hold:
- **Never change** the bundle ID (`net.ponnekanti.lockit`), the signing identity, or `SUPublicEDKey`. Never point `SUFeedURL` elsewhere. Each change breaks updates or settings for every installed copy, and the bundle ID also detaches the UserDefaults archive.
- **Never commit** private keys, `.p12` files, exported EdDSA keys, or DMGs. Never print or log them.
- **Missing signing material:** if the `LockIt Self-Signed` identity or the `LockIt` EdDSA key is missing from the keychain, stop and tell the user. Don’t create replacements: installed copies would reject or mistrust the new build. The user keeps offline backups of both, and restoring them is their job.
- **No Developer ID:** the user chose not to pay for one. Don’t add notarization or hardened-runtime steps unless they ask.
- **Repo visibility:** the repo must stay public. Sparkle and first-time installs fetch release assets without authentication.

### Manual checks

- **Practice Without a Device** opens a Setup Mac and a Partner Mac window that run every real page, including prep, Held PINs and sample recovery. Move each attachment between the windows by dragging its file icon onto the other window, or with **Choose File…** or **Share…**. It simulates typing. To reach it, hold Option while opening the LockIt menu, turn on **Developer Mode**, then choose **Test Locally…**. Developer Mode stays on after that.
- **Test With My iPhone** and **Test With My iPad** type on a real device and set an actual PIN, which is held under **Test PINs**. Use a disposable setup. Clear any recovery sample without submitting it. Retrieve the test PIN before removing the temporary passcode or deleting its saved record.
- To check the recovery resend without waiting 7 minutes, temporarily shorten `Setup.recoveryLifetime`.
