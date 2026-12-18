# LockIt

Download the latest [LockIt.dmg](https://github.com/manavponnekanti/LockIt/releases/latest/download/LockIt.dmg). The [maintainer and agent handoff](AGENTS.md) covers the architecture, saved data, build steps, and verification history.

Both partners use the same Mac app. Choose **Set Up an iPhone or iPad** to start, or **Open Attachment…** to help someone else. Use **Share…** to exchange the invitation, acceptance, encrypted PIN, and receipt in your existing private conversation. Your partner can use **Held PINs** to retrieve the PIN and give it to you when needed.

Open **LockIt.dmg** and drag **LockIt** into **Applications**. LockIt isn’t notarized by Apple, so the first launch is blocked. Open **System Settings › Privacy & Security** and click **Open Anyway**. You only need to do this once: LockIt installs later updates itself, and **LockIt → Check for Updates…** checks on demand. LockIt asks for Bluetooth access at launch until you decide. If you skipped it, choose **Allow Bluetooth…** on the home screen or **LockIt → Request Bluetooth Access…**. Bluetooth is needed only on the Mac next to the iPhone or iPad.

## Setup

LockIt walks through one page per step. Each page shows the exact Settings path.

1. **Prepare.** Turn off **Settings › Screen Time › Share Across Devices**. If you have no Screen Time passcode, set a temporary one such as `1234` under **Lock Screen Time Settings**. Under **App Limits**, add your limits and turn on **Block at End of Limit**. (Some versions call this Time Allowances.) Then name the device.
2. **Exchange.** Share the invitation, open your partner’s acceptance, share the encrypted PIN, then open the receipt.
3. **Connect.** LockIt acts as a Bluetooth keyboard. On the device, open **Settings › Bluetooth** and tap **LockIt Keyboard** under Other Devices.
4. **Open the passcode prompt.** Choose **Change Screen Time Passcode**. To add Apple Account recovery, turn the passcode off and choose **Lock Screen Time Settings** instead. While the Mac is connected, the device’s on-screen keyboard is hidden. Type the current passcode on the Mac and choose **Type It**.
5. **Enter the PIN.** Choose **Fill PIN**. When the device asks you to re-enter the passcode, choose **Repeat PIN**. Look away while LockIt types. Confirm once the device accepts it.

When setup is done, forget this Mac under **Settings › Bluetooth** to bring the on-screen keyboard back. It may be listed under the Mac’s name or as LockIt Keyboard.

## Optional recovery

Choose **Set Up Recovery** while the device shows Apple’s first-time passcode recovery screen. Tap the empty password field, choose **Type Test Text**, check that it shows as dots, then choose **Clear Field**. Your partner encrypts a reply on their Mac. Back on the setup Mac, tap each field on the device, then choose **Fill Email** or **Fill Password**. Submit on the device, then finish in LockIt. The keyboard types printable ASCII only. **Skip Recovery** skips enrollment and keeps the partner’s saved PIN available.

Once recovery is linked, don’t turn off the passcode to change it later. Change it to something simple like `1234`, then use LockIt to replace it. That way the recovery account stays linked.

## Test locally

Hold **Option** while opening the macOS **LockIt** menu to reveal **Developer Mode**. Turn it on to show **Test Locally…** and the **Test in Notes** check on the Connect page. **Practice Without a Device** passes the invitation, PIN, and receipt between both roles and simulates typing. It does not save a PIN in Keychain.

**Test With My iPhone** or **Test With My iPad** types on a real device over Bluetooth and sets a real Screen Time PIN. **Test PINs** keeps that PIN separate from your normal setups, including after you quit. Clear the sample recovery details without submitting them. Use the saved test PIN to remove the temporary passcode when finished.

## Build and release

Run `./build-app.sh` on macOS with Swift 6. It produces `dist/LockIt.dmg`, a universal disk image for macOS 15 and later. Add `--native` to build only for the current Mac.

Builds are signed with the self-signed **LockIt Self-Signed** certificate from the maintainer’s login keychain. Set `LOCKIT_SIGN_IDENTITY` to use another identity, or `-` for ad-hoc signing.

To publish an update, commit your changes and run `./release.sh "What changed"`. The script:
1. bumps the build number,
2. builds and signs the app,
3. signs the update for Sparkle,
4. commits and tags the release,
5. uploads the DMG and `appcast.xml` to GitHub Releases.

Installed copies pick up the update automatically.
