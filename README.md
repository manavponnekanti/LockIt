# LockIt

LockIt locks Screen Time on your iPhone or iPad with a passcode that only someone you trust knows.

You pick the app limits. LockIt sets a random four-digit Screen Time passcode that you never see, and your partner keeps it. When you need a limit lifted, you ask them.

## How it works

- **Two Macs, one app.** You run LockIt on the Mac next to your iPhone or iPad. Your partner runs LockIt on their own Mac, wherever they are.
- **No accounts or servers.** You and your partner swap two small `.lockit` files in a conversation you already share, such as Messages or email: your invitation and their reply. The reply is encrypted, so only your copy of LockIt can open it.
- **You never see the PIN.** Your Mac pairs with your iPhone or iPad as a Bluetooth keyboard and types the PIN into the passcode prompt for you. The PIN appears on screen only as dots.
- **Your partner keeps it.** Their copy of LockIt creates the PIN and saves it under **Held PINs**, where they can look it up whenever you need it.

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
2. **Choose recovery.** Decide whether to link your partner’s iCloud account for passcode recovery (see below).
3. **Invite your partner.** Share the invitation. When their reply arrives, drag it from the conversation onto the LockIt window. You can also drag LockIt’s file icon straight into a conversation instead of using **Share…**.
4. **Connect.** On the device, go to **Settings › Bluetooth** and tap **LockIt Keyboard**. It may appear as your Mac’s name instead. While the Mac is connected, the device’s on-screen keyboard is hidden, so LockIt has buttons to type for you.
5. **Set the PIN.** On the device, choose **Change Screen Time Passcode**, then choose **Fill PIN** and **Repeat PIN** in LockIt. Look away while it types. If Apple then asks for a recovery account, leave that screen open if you chose recovery, or swipe it away if you didn’t, and choose **PIN Accepted**.

## Change your limits later

Choose **Edit Screen Time Settings**, pick the device, and send the request to your partner. When their approval arrives, connect the device as a keyboard and go to **Settings › Screen Time › App Limits**. Each time the device asks for the Screen Time passcode, choose **Type PIN**. When you’re finished, choose **Done Editing**, which clears the PIN from your Mac. Your partner has 10 minutes to approve a request. If the device isn’t listed, choose **Another device** and type its name; LockIt remembers it once your partner approves.

If your partner gets an edit request, they choose which held PIN it’s for and choose **Approve**, or simply don’t reply to decline. While Screen Time is unlocked, any of its settings can be changed.

## Hold a PIN for someone

1. Drag the invitation they send you onto the LockIt window, or double-click it. If they asked for recovery, you can enter your iCloud details there, or leave them blank to skip it.
2. Choose **Create Reply**. LockIt creates the PIN, saves it under **Held PINs**, and prepares the reply. Choose **Share…** to send it.
3. Also save the PIN somewhere you keep passwords, such as the Passwords app, in case your Mac is lost. **Copy PIN** helps.
4. To look up a PIN later, open **Held PINs** and choose **Reveal**. To send a reply again while its invitation is still valid, click the ⋯ button beside the PIN and choose **Resend Reply**.

Only accept invitations from someone you know, sent in a conversation you trust.

## Optional: iCloud recovery

When a Screen Time passcode is set for the first time, Apple offers to link an iCloud account so the passcode can be reset if it’s forgotten. Without one, the lock can be bypassed with the device’s own iCloud account. LockIt can link your partner’s account instead, which is the hardest setup to get around.

To use it, choose **Link your partner’s iCloud** before you create the invitation, and make sure your partner is available. They add their iCloud details to their reply, and the details can be used for seven minutes from when you create the invitation, so keep LockIt open. Dismiss Apple’s recovery prompt when you set the temporary passcode. After the new PIN, Apple asks for a recovery account again: leave that screen open, choose **PIN Accepted**, and LockIt types your partner’s details into the device. If the details expired, or LockIt was closed, choose **Resend Request** and your partner enters them again.

If you follow the steps you won’t see your partner’s password, but you could easily cheat to get it. So your partner should either:

- use a new iCloud account linked to nothing valuable,
- only do this if they’d trust you with the password, or
- skip recovery.

## Privacy

- Replies are encrypted end to end. Invitations expire after 48 hours, and recovery details after seven minutes.
- The PIN is stored in your partner’s LockIt settings on their Mac. Your Mac deletes its copy once the device accepts it.
- LockIt has no server. Its only network use is checking GitHub for updates.

---

Building LockIt or contributing? See [AGENTS.md](AGENTS.md).
