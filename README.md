# LockIt

LockIt locks Screen Time on your iPhone or iPad with a passcode that only someone you trust knows.

You pick the app limits. LockIt sets a random four-digit Screen Time passcode that you never see, and your partner keeps it. When you need a limit lifted, you ask them.

## How it works

- **Two Macs, one app.** You run LockIt on the Mac next to your iPhone or iPad. Your partner runs LockIt on their own Mac, wherever they are.
- **No accounts or servers.** You and your partner swap small `.lockit` files in a conversation you already share, such as Messages or email. Each file is encrypted, so only the other person’s copy of LockIt can open it.
- **You never see the PIN.** Your Mac pairs with your iPhone or iPad as a Bluetooth keyboard and types the PIN into the passcode prompt for you. The PIN appears on screen only as dots.
- **Your partner keeps it.** The PIN is saved in their Mac’s Keychain under **Held PINs**, where they can look it up whenever you need it.

## What you need

- A Mac with Bluetooth, running macOS 15 or later, next to the iPhone or iPad.
- A partner with a Mac who also installs LockIt.
- A private conversation you both already use.

## Install

1. Download [LockIt.dmg](https://github.com/manavponnekanti/LockIt/releases/latest/download/LockIt.dmg), open it, and drag **LockIt** into **Applications**.
2. The first time you open it, macOS blocks it because it isn’t from the App Store or a registered developer. Go to **System Settings › Privacy & Security** and click **Open Anyway**. You only need to do this once.
3. Allow Bluetooth when LockIt asks. If you skipped that, choose **LockIt › Request Bluetooth Access…**.

LockIt keeps itself up to date. To check now, choose **LockIt › Check for Updates…**.

## Set up your iPhone or iPad

Choose **Set Up an iPhone or iPad** and follow the pages. Each one shows exactly where to go in Settings.

1. **Prepare the device.** Turn off Share Across Devices. Set a temporary Screen Time passcode such as 1234. Add your app limits with **Block at End of Limit** turned on.
2. **Invite your partner.** Share the invitation. When their reply arrives, drag it from the conversation onto the LockIt window, then share the encrypted PIN. Wait for their receipt. You can also drag LockIt’s file icon straight into a conversation instead of using **Share…**.
3. **Connect.** On the device, go to **Settings › Bluetooth** and tap **LockIt Keyboard**. It may appear as your Mac’s name instead. While the Mac is connected, the device’s on-screen keyboard is hidden, so LockIt has buttons to type for you.
4. **Set the PIN.** On the device, choose **Change Screen Time Passcode**, then choose **Fill PIN** and **Repeat PIN** in LockIt. Look away while it types. If Apple asks for a recovery account, leave that screen open. LockIt then offers to link your partner’s account, which you can skip.
5. **Finish.** In **Settings › Bluetooth**, forget this Mac to get your on-screen keyboard back.

## Hold a PIN for someone

1. Drag the invitation they send you onto the LockIt window, or double-click it, and choose **Accept Invitation**. Share the reply.
2. When the encrypted PIN arrives, drag it onto LockIt. LockIt saves it and creates a receipt. Choose **Share…** to send that back. To send it again later, open **Held PINs**, click the ⋯ button beside the PIN, and choose **Share Receipt**.
3. If they want to link your iCloud account for recovery, choose **Provide a Recovery Address** and drag in their request when it arrives. Otherwise choose **Done**.
4. To look up a PIN later, open **Held PINs** and choose **Reveal**.

Only accept invitations from someone you know, sent in a conversation you trust.

## Optional: iCloud recovery

When a Screen Time passcode is set for the first time, Apple offers to link an iCloud account so the passcode can be reset if it’s forgotten. Without one, the lock can be bypassed with the device’s own iCloud account. LockIt can link your partner’s account instead, which is the hardest setup to get around.

To use it, dismiss Apple’s recovery prompt when you set the temporary passcode. After the new PIN, Apple asks for a recovery account again. Leave that screen open, choose **PIN Accepted**, then **Set Up Recovery** to send the request. If you linked recovery in an earlier setup, skip this. Your partner has five minutes to enter their iCloud details on their own Mac. If the request expires, send a new one. LockIt then types the details into the device.

If you follow the steps you won’t see your partner’s password, but you could easily cheat to get it. So your partner should either:

- use a new iCloud account linked to nothing valuable,
- only do this if they’d trust you with the password, or
- skip recovery.

If you link recovery and later need a new passcode, change it with LockIt instead of turning it off. Changing it keeps the recovery account linked.

## Privacy

- Attachments are encrypted end to end. Invitations expire after 48 hours, and recovery requests after five minutes.
- The PIN is stored only in your partner’s Keychain. Your Mac deletes its copy once the device accepts it.
- LockIt has no server. Its only network use is checking GitHub for updates.

---

Building LockIt or contributing? See [AGENTS.md](AGENTS.md).
